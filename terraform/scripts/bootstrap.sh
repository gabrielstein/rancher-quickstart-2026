#!/usr/bin/env bash
# rancher-quickstart-2026 - Bootstrap jeder VM (läuft per cloud-init/systemd in der VM)
#
# Ersetzt Ansible: Auf dem KVM-Host wird nur Terraform gebraucht.
# Rollen (aus /etc/rqs/env, von Terraform erzeugt):
#   ROLE=server + IS_RANCHER=1  -> Single-Node RKE2 + cert-manager + Rancher
#   ROLE=server                 -> Downstream Control Plane (cp-1 importiert den Cluster in Rancher)
#   ROLE=agent                  -> Downstream Worker
#
# Log:    /var/log/rqs-bootstrap.log   bzw.  journalctl -u rqs-bootstrap
# Fertig: /var/lib/rqs-bootstrap.done
set -euo pipefail

# shellcheck disable=SC1091
source /etc/rqs/env

KUBECTL=/var/lib/rancher/rke2/bin/kubectl
export KUBECONFIG=/etc/rancher/rke2/rke2.yaml
export PATH="/usr/local/bin:/var/lib/rancher/rke2/bin:${PATH}"

log() { echo "[$(date '+%F %T')] $*"; }

# retry <versuche> <pause-sekunden> <befehl...>
retry() {
  local tries=$1 delay=$2 i
  shift 2
  for ((i = 1; i <= tries; i++)); do
    if "$@"; then return 0; fi
    sleep "$delay"
  done
  log "FEHLER: '$*' war nach ${tries} Versuchen nicht erfolgreich"
  return 1
}

json_str() { jq -Rn --arg v "$1" '$v'; }

############################################
# Betriebssystem
############################################
prepare_os() {
  log "Betriebssystem vorbereiten"
  # iptables wird vom CNI-Plugin "portmap" für hostPorts (Ingress 80/443) gebraucht.
  # Fehlt es, schlägt jede Ingress-Pod-Sandbox fehl und verbraucht dabei eine Pod-IP.
  retry 10 15 zypper -n --gpg-auto-import-keys install curl tar gzip openssl jq iptables

  local e name
  IFS=';' read -ra entries <<< "${ALL_HOSTS}"
  for e in "${entries[@]}"; do
    name=${e#* }
    grep -qE "[[:space:]]${name}([[:space:]]|$)" /etc/hosts || echo "$e" >> /etc/hosts
  done

  swapoff -a || true
  sed -i -E 's/^([^#].*[[:space:]]swap[[:space:]].*)$/# \1/' /etc/fstab

  systemctl disable --now firewalld 2>/dev/null || true

  # Quickstart: SELinux permissive (RKE2 wird per Tarball installiert)
  if command -v getenforce >/dev/null 2>&1 && [ "$(getenforce)" = "Enforcing" ]; then
    setenforce 0
  fi
  if [ -f /etc/selinux/config ]; then
    sed -i 's/^SELINUX=.*/SELINUX=permissive/' /etc/selinux/config
  fi

  modprobe overlay
  modprobe br_netfilter
  printf 'overlay\nbr_netfilter\n' > /etc/modules-load.d/rke2.conf

  cat > /etc/sysctl.d/90-rke2.conf <<'EOF'
net.ipv4.ip_forward = 1
net.bridge.bridge-nf-call-iptables = 1
net.bridge.bridge-nf-call-ip6tables = 1
fs.inotify.max_user_instances = 8192
fs.inotify.max_user_watches = 524288
EOF
  sysctl --system > /dev/null

  if systemctl is-active --quiet NetworkManager; then
    mkdir -p /etc/NetworkManager/conf.d
    cat > /etc/NetworkManager/conf.d/rke2-canal.conf <<'EOF'
[keyfile]
unmanaged-devices=interface-name:cali*;interface-name:flannel*
EOF
    systemctl reload NetworkManager || true
  fi
}

############################################
# RKE2
############################################
write_rke2_config() {
  local type=$1 f=/etc/rancher/rke2/config.yaml s
  mkdir -p /etc/rancher/rke2
  {
    echo "# erzeugt von rancher-quickstart-2026"
    echo "token: ${RKE2_TOKEN}"
    if [ -n "${JOIN_SERVER_IP}" ]; then
      echo "server: https://${JOIN_SERVER_IP}:9345"
    fi
    echo "node-ip: ${NODE_IP}"
    if [ "$type" = "server" ]; then
      echo 'write-kubeconfig-mode: "0600"'
      echo "tls-san:"
      for s in ${TLS_SANS}; do echo "  - ${s}"; done
      if [ "${CP_TAINT}" = "true" ]; then
        echo "node-taint:"
        echo '  - "node-role.kubernetes.io/control-plane:NoSchedule"'
      fi
    fi
    if [ "${RANCHER_EDITION}" = "prime" ]; then
      echo "system-default-registry: ${PRIME_REGISTRY}"
    fi
  } > "$f"
  chmod 600 "$f"
}

install_rke2() {
  local type=$1
  if [ -x /usr/local/bin/rke2 ]; then
    log "RKE2 ist bereits installiert"
    return 0
  fi
  local env_args=("INSTALL_RKE2_TYPE=${type}" "INSTALL_RKE2_METHOD=tar")
  if [ -n "${RKE2_VERSION}" ]; then
    env_args+=("INSTALL_RKE2_VERSION=${RKE2_VERSION}")
  else
    env_args+=("INSTALL_RKE2_CHANNEL=${RKE2_CHANNEL}")
  fi
  if [ "${RANCHER_EDITION}" = "prime" ] && [ -n "${PRIME_ARTIFACTS_URL}" ]; then
    env_args+=("INSTALL_RKE2_ARTIFACT_URL=${PRIME_ARTIFACTS_URL}/rke2")
  fi
  log "RKE2 (${type}) installieren"
  retry 20 15 curl -sfL https://get.rke2.io -o /root/rke2-install.sh
  retry 5 30 env "${env_args[@]}" sh /root/rke2-install.sh
}

supervisor_up() { curl -sfk "https://$1:9345/ping" -o /dev/null; }

wait_supervisor() {
  log "Warte auf RKE2-Server $1:9345"
  retry 360 10 supervisor_up "$1"
}

node_ready() {
  [ "$("$KUBECTL" get node "${NODE_NAME}" \
    -o jsonpath='{.status.conditions[?(@.type=="Ready")].status}' 2>/dev/null)" = "True" ]
}

# kubectl für root und den SSH-Benutzer (z.B. "rancher") einrichten
setup_kubectl_env() {
  local home group
  ln -sf "$KUBECTL" /usr/local/bin/kubectl
  # Kein globales KUBECONFIG: jeder Benutzer nutzt ~/.kube/config
  echo 'export PATH=$PATH:/var/lib/rancher/rke2/bin' > /etc/profile.d/rke2.sh

  mkdir -p /root/.kube
  ln -sf /etc/rancher/rke2/rke2.yaml /root/.kube/config

  if [ -n "${SSH_USER:-}" ] && id "${SSH_USER}" > /dev/null 2>&1; then
    home=$(getent passwd "${SSH_USER}" | cut -d: -f6)
    group=$(id -gn "${SSH_USER}")
    install -d -m 700 -o "${SSH_USER}" -g "$group" "$home/.kube"
    install -m 600 -o "${SSH_USER}" -g "$group" /etc/rancher/rke2/rke2.yaml "$home/.kube/config"
    log "kubectl für Benutzer ${SSH_USER} eingerichtet"
  fi
}

############################################
# CoreDNS: Rancher-Hostname fest auflösen
############################################
# Viele Router blockieren DNS-Antworten mit privaten IPs (DNS-Rebinding-Schutz),
# dann können Pods rancher.<IP>.sslip.io nicht auflösen und der cattle-cluster-agent
# bleibt hängen. Ein hosts-Eintrag in CoreDNS macht den Quickstart unabhängig davon.
write_coredns_hosts() {
  local dir=/var/lib/rancher/rke2/server/manifests
  mkdir -p "$dir"
  cat > "$dir/rqs-coredns.yaml" << EOF
apiVersion: helm.cattle.io/v1
kind: HelmChartConfig
metadata:
  name: rke2-coredns
  namespace: kube-system
spec:
  valuesContent: |-
    servers:
      - zones:
          - zone: .
        port: 53
        plugins:
          - name: errors
          - name: health
            configBlock: |-
              lameduck 5s
          - name: ready
          - name: hosts
            configBlock: |-
              ${RANCHER_IP} ${RANCHER_HOSTNAME}
              fallthrough
          - name: kubernetes
            parameters: cluster.local in-addr.arpa ip6.arpa
            configBlock: |-
              pods insecure
              fallthrough in-addr.arpa ip6.arpa
              ttl 30
          - name: prometheus
            parameters: 0.0.0.0:9153
          - name: forward
            parameters: . /etc/resolv.conf
          - name: cache
            parameters: 30
          - name: loop
          - name: reload
          - name: loadbalance
EOF
  log "CoreDNS: ${RANCHER_HOSTNAME} -> ${RANCHER_IP}"
}

############################################
# Rancher (nur Rancher-Node)
############################################
install_rancher() {
  log "Helm installieren"
  if [ ! -x /usr/local/bin/helm ]; then
    retry 10 15 bash -c 'curl -fsSL https://raw.githubusercontent.com/helm/helm/main/scripts/get-helm-3 | HELM_INSTALL_DIR=/usr/local/bin bash'
  fi

  retry 5 15 helm repo add jetstack https://charts.jetstack.io --force-update

  local repo
  if [ "${RANCHER_EDITION}" = "prime" ]; then
    repo=rancher-prime
    if [ -n "${RANCHER_PRIME_REPO_USERNAME}" ]; then
      printf '%s' "${RANCHER_PRIME_REPO_PASSWORD}" | helm repo add rancher-prime "${RANCHER_PRIME_CHART_REPO}" \
        --force-update --username "${RANCHER_PRIME_REPO_USERNAME}" --password-stdin
    else
      retry 5 15 helm repo add rancher-prime "${RANCHER_PRIME_CHART_REPO}" --force-update
    fi
  else
    repo=rancher-stable
    retry 5 15 helm repo add rancher-stable "${RANCHER_COMMUNITY_CHART_REPO}" --force-update
  fi
  retry 5 15 helm repo update

  log "cert-manager installieren"
  local cm_args=()
  if [ -n "${CERT_MANAGER_VERSION}" ]; then cm_args=(--version "${CERT_MANAGER_VERSION}"); fi
  retry 3 30 helm upgrade --install cert-manager jetstack/cert-manager \
    --namespace cert-manager --create-namespace \
    --set crds.enabled=true --wait --timeout 10m "${cm_args[@]}"

  log "Rancher (${RANCHER_EDITION}) installieren"
  (
    umask 077
    {
      echo "hostname: $(json_str "${RANCHER_HOSTNAME}")"
      echo "bootstrapPassword: $(json_str "${RANCHER_ADMIN_PASSWORD}")"
      echo "replicas: 1"
      echo "ingress:"
      echo "  tls:"
      echo "    source: rancher"
      if [ -n "${RANCHER_INGRESS_CLASS}" ]; then
        echo "  ingressClassName: $(json_str "${RANCHER_INGRESS_CLASS}")"
      fi
      if [ "${RANCHER_EDITION}" = "prime" ]; then
        echo "systemDefaultRegistry: $(json_str "${PRIME_REGISTRY}")"
        if [ -n "${RANCHER_PRIME_REGISTRATION_CODE}" ]; then
          echo "registration:"
          echo "  enabled: true"
          echo "  regCode: $(json_str "${RANCHER_PRIME_REGISTRATION_CODE}")"
        fi
      fi
    } > /root/rancher-values.yaml
  )

  local r_args=()
  if [ -n "${RANCHER_VERSION}" ]; then r_args=(--version "${RANCHER_VERSION}"); fi
  log "Rancher-Chart erlaubt: $(helm show chart "${repo}/rancher" "${r_args[@]}" 2>/dev/null | grep -E '^kubeVersion:' || echo 'kubeVersion unbekannt'), Cluster: $("$KUBECTL" version -o json 2>/dev/null | jq -r '.serverVersion.gitVersion')"
  if ! retry 3 30 helm upgrade --install rancher "${repo}/rancher" \
    --namespace cattle-system --create-namespace \
    --values /root/rancher-values.yaml --wait --timeout 20m "${r_args[@]}"; then
    log "HINWEIS: Bei 'chart requires kubeVersion' ist RKE2 neuer als von Rancher unterstützt."
    log "         rke2_channel (z.B. v1.36) oder rke2_version in terraform.tfvars passend setzen und neu aufbauen."
    return 1
  fi

  kubectl -n cattle-system rollout status deploy/rancher --timeout=15m
  log "Rancher läuft: https://${RANCHER_HOSTNAME}"
}

############################################
# Downstream-Cluster in Rancher importieren (nur cp-1)
############################################
import_into_rancher() {
  local R="https://${RANCHER_HOSTNAME}" token="" cid="" manifest="" code

  rcurl() { curl -sk --resolve "${RANCHER_HOSTNAME}:443:${RANCHER_IP}" "$@"; }
  api() { rcurl -sf -H "Authorization: Bearer ${token}" -H 'Content-Type: application/json' "$@"; }
  rancher_up() { rcurl -sf "$R/ping" | grep -q pong; }
  login() {
    token=$(rcurl -sf -X POST "$R/v3-public/localProviders/local?action=login" \
      -H 'Content-Type: application/json' \
      -d "$(jq -n --arg p "${RANCHER_ADMIN_PASSWORD}" '{username:"admin",password:$p,responseType:"json"}')" \
      | jq -r '.token // empty')
    [ -n "$token" ]
  }
  set_setting() { api -X PUT "$R/v3/settings/$1" -d "$(jq -n --arg v "$2" '{value:$v}')" > /dev/null; }
  get_cid() {
    cid=$(api "$R/v1/provisioning.cattle.io.clusters/fleet-default/${CLUSTER_NAME}" | jq -r '.status.clusterName // empty')
    [ -n "$cid" ]
  }
  get_manifest() {
    manifest=$(api "$R/v3/clusterregistrationtokens?clusterId=${cid}" \
      | jq -r '[.data[].manifestUrl // empty | select(. != "")][0] // empty')
    [ -n "$manifest" ]
  }
  apply_manifest() { rcurl -sf "$manifest" | "$KUBECTL" apply -f -; }
  cluster_active() { [ "$(api "$R/v3/clusters/${cid}" | jq -r '.state // empty')" = "active" ]; }

  log "Warte auf Rancher ${R} (kann 20-30 Minuten dauern)"
  retry 360 10 rancher_up
  retry 60 10 login

  log "Rancher-Grundeinstellungen setzen"
  retry 10 5 set_setting server-url "$R"
  retry 10 5 set_setting eula-agreed "$(date -u +%Y-%m-%dT%H:%M:%SZ)"
  retry 10 5 set_setting first-login false

  code=$(rcurl -s -o /dev/null -w '%{http_code}' -H "Authorization: Bearer ${token}" \
    "$R/v1/provisioning.cattle.io.clusters/fleet-default/${CLUSTER_NAME}")
  if [ "$code" = "404" ]; then
    log "Importierten Cluster '${CLUSTER_NAME}' anlegen"
    api -X POST "$R/v1/provisioning.cattle.io.clusters" \
      -d "$(jq -n --arg n "${CLUSTER_NAME}" '{type:"provisioning.cattle.io.cluster",metadata:{name:$n,namespace:"fleet-default"},spec:{}}')" > /dev/null
  fi

  retry 60 5 get_cid
  retry 60 5 get_manifest
  log "Import-Manifest anwenden"
  retry 10 15 apply_manifest
  log "Warte, bis '${CLUSTER_NAME}' in Rancher aktiv ist"
  if ! retry 120 10 cluster_active; then
    log "Cluster ist nach 20 Minuten nicht aktiv. Zustand des Agents:"
    "$KUBECTL" -n cattle-system get pods -o wide || true
    "$KUBECTL" -n cattle-system logs deploy/cattle-cluster-agent --tail=20 || true
    return 1
  fi
  log "Cluster '${CLUSTER_NAME}' ist in Rancher importiert und aktiv"
}

############################################
# Ablauf
############################################
main() {
  log "Bootstrap startet: ${NODE_NAME} (${ROLE})"
  prepare_os

  case "${ROLE}" in
    server)
      write_rke2_config server
      write_coredns_hosts
      install_rke2 server
      if [ -n "${WAIT_FOR_IP}" ]; then wait_supervisor "${WAIT_FOR_IP}"; fi
      log "rke2-server starten"
      systemctl enable --now rke2-server
      retry 120 10 node_ready
      setup_kubectl_env
      if [ "${IS_RANCHER}" = "1" ]; then install_rancher; fi
      if [ "${DO_IMPORT}" = "1" ]; then import_into_rancher; fi
      ;;
    agent)
      write_rke2_config agent
      install_rke2 agent
      wait_supervisor "${JOIN_SERVER_IP}"
      log "rke2-agent starten"
      systemctl enable --now rke2-agent
      ;;
    *)
      log "Unbekannte Rolle: ${ROLE}"
      exit 1
      ;;
  esac

  touch /var/lib/rqs-bootstrap.done
  log "FERTIG: ${NODE_NAME}"
}

# ./rqs-bootstrap.sh import  -> nur den Import in Rancher (erneut) ausführen (cp-1)
# ./rqs-bootstrap.sh coredns -> nur den CoreDNS-hosts-Eintrag schreiben (Server-Nodes)
case "${1:-}" in
  import) import_into_rancher; exit $? ;;
  coredns) write_coredns_hosts; exit $? ;;
esac

main "$@"
