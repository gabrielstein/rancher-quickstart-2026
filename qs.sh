#!/usr/bin/env bash
# rancher-quickstart-2026 - Steuerskript
#
# Braucht auf dem KVM-Host NUR eines davon:
#   - terraform  oder  tofu (OpenTofu)  im PATH, oder
#   - podman (z.B. SL Micro) -> Terraform läuft dann als Container, ohne Installation.
#
# Aufruf (auf SL Micro als root):  ./qs.sh up
set -euo pipefail

REPO_DIR="$(cd "$(dirname "$0")" && pwd)"
TF_DIR="${REPO_DIR}/terraform"
TF_IMAGE="${TF_IMAGE:-docker.io/hashicorp/terraform:latest}"
STORAGE_POOL="${STORAGE_POOL:-images}"
SSH_OPTS=(-o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o LogLevel=ERROR -o ConnectTimeout=5)
if [ -n "${SSH_KEY:-}" ]; then SSH_OPTS+=(-i "${SSH_KEY}"); fi

tf() {
  if [ -n "${TF_BIN:-}" ]; then
    (cd "$TF_DIR" && "$TF_BIN" "$@")
  elif command -v terraform > /dev/null 2>&1; then
    (cd "$TF_DIR" && terraform "$@")
  elif command -v tofu > /dev/null 2>&1; then
    (cd "$TF_DIR" && tofu "$@")
  elif command -v podman > /dev/null 2>&1; then
    local args=(run --rm --network host --security-opt label=disable
      -v "${REPO_DIR}:/work" -w /work/terraform)
    if [ -t 0 ] && [ -t 1 ]; then args+=(-it); fi
    if [ -d /var/run/libvirt ]; then args+=(-v /var/run/libvirt:/var/run/libvirt); fi
    if [ -d "${HOME}/.ssh" ]; then args+=(-v "${HOME}/.ssh:/root/.ssh:ro"); fi
    local v
    for v in $(env | grep -o '^TF_VAR_[A-Za-z0-9_]*' || true); do args+=(-e "$v"); done
    podman "${args[@]}" "$TF_IMAGE" "$@"
  else
    echo "Weder terraform, tofu noch podman gefunden." >&2
    exit 1
  fi
}

out() { tf output -raw "$1" | tr -d '\r'; }

check() {
  local ok=0
  echo "== Prüfung KVM-Host =="
  if [ -S /var/run/libvirt/libvirt-sock ]; then
    echo "OK   /var/run/libvirt/libvirt-sock vorhanden"
  else
    echo "FEHLT /var/run/libvirt/libvirt-sock  -> systemctl enable --now virtproxyd.socket (siehe README)"
    ok=1
  fi
  if command -v virsh > /dev/null 2>&1; then
    virsh -c qemu:///system pool-info "${STORAGE_POOL}" > /dev/null 2>&1 \
      && echo "OK   Storage-Pool '${STORAGE_POOL}'" || { echo "FEHLT Storage-Pool '${STORAGE_POOL}'"; ok=1; }
    virsh -c qemu:///system net-info default > /dev/null 2>&1 \
      && echo "OK   libvirt-Netz 'default'" || { echo "FEHLT libvirt-Netz 'default'"; ok=1; }
    if virsh -c qemu:///system net-dumpxml default 2> /dev/null | grep -q "<interface dev="; then
      echo "HINWEIS libvirt-Netz 'default' nutzt macvtap (<interface dev=...>): Der KVM-Host selbst"
      echo "        kann die VMs dann NICHT erreichen (SSH, Port 443). Von einem anderen LAN-Rechner"
      echo "        testen oder eine Linux-Bridge (br0) verwenden, siehe README."
    fi
  fi
  if [ -f "${HOME}/.ssh/id_ed25519.pub" ]; then
    echo "OK   SSH-Key ~/.ssh/id_ed25519.pub"
  else
    echo "FEHLT SSH-Key -> ssh-keygen -t ed25519"
    ok=1
  fi
  if [ -f "${TF_DIR}/terraform.tfvars" ]; then
    echo "OK   terraform/terraform.tfvars"
  else
    echo "FEHLT terraform/terraform.tfvars -> cp terraform/terraform.tfvars.example terraform/terraform.tfvars"
    ok=1
  fi
  return $ok
}

status() {
  local user ip
  user=$(out ssh_user)
  for ip in $(out node_ips); do
    printf '%-16s ' "$ip"
    ssh "${SSH_OPTS[@]}" "${user}@${ip}" \
      'if [ -f /var/lib/rqs-bootstrap.done ]; then echo "FERTIG"; else sudo tail -n 1 /var/log/rqs-bootstrap.log 2>/dev/null || echo "startet ..."; fi' \
      2> /dev/null || echo "noch nicht per SSH erreichbar"
  done
}

kubeconfig() {
  local user cp rancher
  user=$(out ssh_user)
  cp=$(out first_controlplane_ip)
  rancher=$(out rancher_ip)
  fetch() {
    ssh "${SSH_OPTS[@]}" "${user}@$1" 'sudo cat /etc/rancher/rke2/rke2.yaml' \
      | sed "s#https://127.0.0.1:6443#https://$1:6443#" > "$2"
    chmod 600 "$2"
    echo "geschrieben: $2"
  }
  fetch "$cp" "${REPO_DIR}/kubeconfig-downstream.yaml"
  fetch "$rancher" "${REPO_DIR}/kubeconfig-rancher.yaml"
}

# kubectl für den SSH-Benutzer auf laufenden VMs nachrüsten (Rancher-Node + Control Plane)
kubectl_access() {
  local user ip
  user=$(out ssh_user)
  for ip in $(out node_ips); do
    printf '%-16s ' "$ip"
    ssh "${SSH_OPTS[@]}" "${user}@${ip}" "sudo bash -s -- ${user}" << 'EOF' || echo "nicht per SSH erreichbar"
U=$1
KC=/etc/rancher/rke2/rke2.yaml
if [ ! -f "$KC" ]; then echo "$(hostname): Worker/kein Server-Node, übersprungen"; exit 0; fi
ln -sf /var/lib/rancher/rke2/bin/kubectl /usr/local/bin/kubectl
echo 'export PATH=$PATH:/var/lib/rancher/rke2/bin' > /etc/profile.d/rke2.sh
mkdir -p /root/.kube && ln -sf "$KC" /root/.kube/config
H=$(getent passwd "$U" | cut -d: -f6)
G=$(id -gn "$U")
install -d -m 700 -o "$U" -g "$G" "$H/.kube"
install -m 600 -o "$U" -g "$G" "$KC" "$H/.kube/config"
echo "$(hostname): kubectl für $U eingerichtet"
EOF
  done
}

# Diagnose aller VMs (oder einer IP): Bootstrap, Dienste, Ports, Log, Pods, Ingress, Helm
diag() {
  local user ip ips
  user=$(out ssh_user)
  ips=${1:-$(out node_ips)}
  for ip in $ips; do
    echo "==================== ${ip} ===================="
    ssh "${SSH_OPTS[@]}" "${user}@${ip}" "sudo bash -s -- ${ip}" << 'EOF' || echo "nicht per SSH erreichbar"
IP=$1
K=/var/lib/rancher/rke2/bin/kubectl
KC=/etc/rancher/rke2/rke2.yaml
if [ -f /var/lib/rqs-bootstrap.done ]; then b=FERTIG; else b="NICHT fertig (rqs-bootstrap: $(systemctl is-active rqs-bootstrap 2>/dev/null))"; fi
echo "-- $(hostname): Bootstrap $b"
echo "-- Dienste: rke2-server=$(systemctl is-active rke2-server 2>/dev/null) rke2-agent=$(systemctl is-active rke2-agent 2>/dev/null)"
echo "-- Lauschende Ports (6443 = API, 9345 = RKE2-Supervisor):"
ss -tlnH 2>/dev/null | awk '{print $4}' | grep -E ':(6443|9345)$' | sort -u | sed 's/^/   /' || true
echo "-- Ingress 80/443 (hostPort per iptables-NAT, erscheint NICHT in ss):"
if iptables -t nat -S 2>/dev/null | grep -q -- '--dport 443'; then echo "   NAT-Regel für 443 vorhanden"; else echo "   keine NAT-Regel für 443 (Ingress-Pod läuft nicht auf diesem Node)"; fi
echo "   HTTPS https://${IP}/ -> HTTP $(curl -sk -o /dev/null --max-time 5 -w '%{http_code}' "https://${IP}/" 2>/dev/null || echo 000)"
echo "-- Letzte Zeilen /var/log/rqs-bootstrap.log:"
tail -n 15 /var/log/rqs-bootstrap.log 2>/dev/null | sed 's/^/   /'
if [ -f "$KC" ] && [ -x "$K" ]; then
  echo "-- Nodes:"
  "$K" --kubeconfig "$KC" get nodes -o wide 2>&1 | sed 's/^/   /'
  echo "-- Pods, die nicht Running/Completed sind:"
  "$K" --kubeconfig "$KC" get pods -A --no-headers 2>&1 | grep -vE ' (Running|Completed) ' | sed 's/^/   /' || echo "   (keine)"
  echo "-- Ingress-Controller:"
  "$K" --kubeconfig "$KC" -n kube-system get ds 2>/dev/null | grep -Ei 'ingress|traefik' | sed 's/^/   /' || echo "   (keiner gefunden)"
  if "$K" --kubeconfig "$KC" get ns cattle-system > /dev/null 2>&1; then
    echo "-- Rancher (cattle-system):"
    "$K" --kubeconfig "$KC" -n cattle-system get pods,ingress 2>&1 | sed 's/^/   /'
  fi
  if [ -x /usr/local/bin/helm ]; then
    echo "-- Helm-Releases:"
    KUBECONFIG="$KC" /usr/local/bin/helm list -A 2>&1 | sed 's/^/   /'
  fi
fi
EOF
  done
}

# Rancher-URL prüfen: wiederholt, bis online (oder mit --watch dauerhaft beobachten)
url_check() {
  local host ip watch=0 ts port body code
  if [ "${1:-}" = "--watch" ]; then watch=1; fi
  host=$(out rancher_url | sed 's#^https://##')
  ip=$(out rancher_ip)
  echo "Prüfe https://${host} (-> ${ip}) alle ${INTERVAL:-10}s, Abbruch mit Strg+C"
  while true; do
    ts=$(date '+%H:%M:%S')
    if timeout 3 bash -c "exec 3<>/dev/tcp/${ip}/443" 2> /dev/null; then port=offen; else port=zu; fi
    body=$(curl -sk --max-time 5 --resolve "${host}:443:${ip}" "https://${host}/ping" 2> /dev/null || true)
    code=$(curl -sk -o /dev/null --max-time 5 -w '%{http_code}' --resolve "${host}:443:${ip}" "https://${host}/" 2> /dev/null || true)
    if [ "$body" = "pong" ]; then
      echo "${ts}  ONLINE   Port 443 ${port} | /ping = pong | HTTP ${code}"
      if [ "$watch" = 0 ]; then echo "Rancher ist erreichbar: https://${host}"; return 0; fi
    else
      echo "${ts}  OFFLINE  Port 443 ${port} | /ping = ${body:-keine Antwort} | HTTP ${code:-000}"
    fi
    sleep "${INTERVAL:-10}"
  done
}

# Reparatur "no IP addresses available": iptables nachinstallieren, verwaiste Pod-IPs
# (host-local IPAM von Canal) freigeben, hängende Pods neu starten.
# ./qs.sh cni-cleanup            -> Rancher-Node
# ./qs.sh cni-cleanup <IP>       -> ein Node
# ./qs.sh cni-cleanup all        -> alle VMs
cni_cleanup() {
  local user rancher_ip ip
  user=$(out ssh_user)
  rancher_ip=$(out rancher_ip)
  if [ "${1:-}" = "all" ]; then
    for ip in $(out node_ips); do cni_cleanup_node "$user" "$ip" "$rancher_ip"; done
  else
    cni_cleanup_node "$user" "${1:-$rancher_ip}" "$rancher_ip"
  fi
}

cni_cleanup_node() {
  local user=$1 target=$2 rancher_ip=$3 kubehost node used
  if [ "$target" = "$rancher_ip" ]; then kubehost=$target; else kubehost=$(out first_controlplane_ip); fi
  node=$(ssh "${SSH_OPTS[@]}" "${user}@${target}" hostname) || { echo "${target}: nicht per SSH erreichbar"; return 0; }
  echo "==== ${node} (${target}), Cluster-API über ${kubehost} ===="

  # 1. iptables sicherstellen (Ursache des Lecks)
  ssh "${SSH_OPTS[@]}" "${user}@${target}" 'sudo bash -s' << 'EOF'
if command -v iptables > /dev/null 2>&1; then
  echo "iptables vorhanden: $(iptables --version)"
else
  echo "iptables fehlt -> installieren"
  zypper -n --gpg-auto-import-keys install iptables > /dev/null && echo "iptables installiert: $(iptables --version)"
fi
EOF

  # 2. IPs aller Pods auf diesem Node, die Kubernetes kennt
  used=$(ssh "${SSH_OPTS[@]}" "${user}@${kubehost}" \
    "sudo /var/lib/rancher/rke2/bin/kubectl --kubeconfig /etc/rancher/rke2/rke2.yaml get pods -A --field-selector spec.nodeName=${node} -o jsonpath='{range .items[*]}{.status.podIP}{\"\\n\"}{end}'" | sort -u | tr '\n' ' ')

  # 3. Verwaiste IP-Reservierungen löschen
  ssh "${SSH_OPTS[@]}" "${user}@${target}" "sudo bash -s -- '${used}'" << 'EOF'
USED=" $1 "
DIR=/var/lib/cni/networks/k8s-pod-network
[ -d "$DIR" ] || { echo "kein $DIR"; exit 0; }
before=$(ls "$DIR" | grep -c '^[0-9]')
freed=0
for f in "$DIR"/[0-9]*; do
  [ -e "$f" ] || continue
  ip=$(basename "$f")
  case "$USED" in *" $ip "*) ;; *) rm -f "$f"; freed=$((freed + 1)) ;; esac
done
echo "Pod-IPs belegt vorher: ${before}, freigegeben: ${freed}, jetzt: $(ls "$DIR" | grep -c '^[0-9]')"
EOF

  # 4. Traefik-/Ingress-Pods und alle hängenden Pods auf dem Node neu starten
  ssh "${SSH_OPTS[@]}" "${user}@${kubehost}" "sudo bash -s -- ${node}" << 'EOF'
K="/var/lib/rancher/rke2/bin/kubectl --kubeconfig /etc/rancher/rke2/rke2.yaml"
$K get pods -A --field-selector spec.nodeName=$1 --no-headers \
  | awk '$4=="ContainerCreating" || $2 ~ /traefik|ingress-nginx/ {print $1, $2}' \
  | sort -u \
  | while read -r ns pod; do echo "Pod neu starten: $ns/$pod"; $K -n "$ns" delete pod "$pod" --wait=false; done
EOF
}

# Import des Downstream-Clusters in Rancher erneut ausführen (auf cp-1)
import_cluster() {
  local user cp
  user=$(out ssh_user)
  cp=$(out first_controlplane_ip)
  echo "== Aktuelles bootstrap.sh nach cp-1 (${cp}) kopieren"
  ssh "${SSH_OPTS[@]}" "${user}@${cp}" 'sudo tee /usr/local/sbin/rqs-bootstrap.sh > /dev/null && sudo chmod 755 /usr/local/sbin/rqs-bootstrap.sh' \
    < "${TF_DIR}/scripts/bootstrap.sh"
  echo "== Import starten (Ausgabe auch in /var/log/rqs-bootstrap.log auf cp-1)"
  ssh "${SSH_OPTS[@]}" "${user}@${cp}" 'sudo /usr/local/sbin/rqs-bootstrap.sh import 2>&1 | sudo tee -a /var/log/rqs-bootstrap.log' || true
  echo "== Agent im Downstream-Cluster"
  ssh "${SSH_OPTS[@]}" "${user}@${cp}" 'sudo bash -s' << 'EOF'
K="/var/lib/rancher/rke2/bin/kubectl --kubeconfig /etc/rancher/rke2/rke2.yaml"
$K -n cattle-system get pods -o wide 2>&1
echo "-- Log cattle-cluster-agent (letzte 15 Zeilen):"
$K -n cattle-system logs deploy/cattle-cluster-agent --tail=15 2>&1
EOF
}

# DNS-Fix für laufende Cluster: Rancher-Hostname per CoreDNS-hosts auflösen, Agent neu starten
dns_fix() {
  local user ip cp
  user=$(out ssh_user)
  cp=$(out first_controlplane_ip)
  for ip in "$(out rancher_ip)" "$cp"; do
    echo "== ${ip}: CoreDNS-Eintrag schreiben"
    ssh "${SSH_OPTS[@]}" "${user}@${ip}" 'sudo tee /usr/local/sbin/rqs-bootstrap.sh > /dev/null && sudo chmod 755 /usr/local/sbin/rqs-bootstrap.sh' \
      < "${TF_DIR}/scripts/bootstrap.sh"
    ssh "${SSH_OPTS[@]}" "${user}@${ip}" 'sudo /usr/local/sbin/rqs-bootstrap.sh coredns'
  done
  echo "== Warte, bis CoreDNS im Downstream-Cluster neu ausgerollt ist, und starte den Agent neu"
  ssh "${SSH_OPTS[@]}" "${user}@${cp}" 'sudo bash -s' << 'EOF'
K="/var/lib/rancher/rke2/bin/kubectl --kubeconfig /etc/rancher/rke2/rke2.yaml"
sleep 30
$K -n kube-system rollout status deploy/rke2-coredns-rke2-coredns --timeout=180s 2>&1 || true
$K -n cattle-system delete pod -l app=cattle-cluster-agent --wait=false 2>&1 || true
sleep 45
echo "-- DNS-Test aus einem Pod:"
. /etc/rqs/env
$K run rqs-dnstest --rm -i --restart=Never --image=registry.rancher.com/rancher/mirrored-library-busybox:1.36.1 \
  -- nslookup "$RANCHER_HOSTNAME" 2>&1 | grep -E 'Name|Address|can.t' || echo "(DNS-Test-Pod nicht möglich, siehe Agent-Log)"
echo "-- Agent:"
$K -n cattle-system get pods -o wide
$K -n cattle-system logs deploy/cattle-cluster-agent --tail=5 2>&1
EOF
}

# Rancher aktualisieren (Helm-Upgrade auf dem Rancher-Node)
#   ./qs.sh rancher-upgrade            -> installierte + verfügbare Versionen anzeigen
#   ./qs.sh rancher-upgrade 2.15.5     -> auf diese Version aktualisieren
#   ./qs.sh rancher-upgrade latest     -> auf die neueste Version
#   YES=1 überspringt die Rückfrage, FORCE=1 erlaubt das Überspringen einer Minor-Version
rancher_upgrade() {
  local user ip target answer
  user=$(out ssh_user)
  ip=$(out rancher_ip)
  target=${1:-}
  if [ -n "$target" ] && [ "${YES:-0}" != "1" ]; then
    read -r -p "Rancher auf '${target}' aktualisieren? Die UI ist dabei einige Minuten nicht erreichbar. [j/N] " answer
    case "$answer" in j | J | y | Y) ;; *) echo "abgebrochen"; return 0 ;; esac
  fi
  ssh "${SSH_OPTS[@]}" "${user}@${ip}" "sudo FORCE=${FORCE:-0} bash -s -- '${target}'" << 'EOF'
set -euo pipefail
. /etc/rqs/env
export KUBECONFIG=/etc/rancher/rke2/rke2.yaml
export PATH=/usr/local/bin:/var/lib/rancher/rke2/bin:$PATH
TARGET=${1:-}
if [ "$RANCHER_EDITION" = "prime" ]; then REPO=rancher-prime; else REPO=rancher-stable; fi

helm repo update > /dev/null
CUR=$(helm list -n cattle-system -f '^rancher$' -o json | jq -r '.[0].chart // ""' | sed 's/^rancher-//')
K8S=$(kubectl version -o json | jq -r '.serverVersion.gitVersion')
echo "Installiert: Rancher ${CUR:-?} (${RANCHER_EDITION}), Kubernetes ${K8S}"
echo "Verfügbar in ${REPO} (neueste 10):"
helm search repo "${REPO}/rancher" --versions | head -n 11 | sed 's/^/   /' || true

if [ -z "$TARGET" ]; then
  echo
  echo "Upgrade starten mit:  ./qs.sh rancher-upgrade <VERSION>   oder   ./qs.sh rancher-upgrade latest"
  exit 0
fi
if [ "$TARGET" = "latest" ]; then
  TARGET=$(helm search repo "${REPO}/rancher" -o json | jq -r '.[0].version')
fi
TARGET=${TARGET#v}
if [ "$TARGET" = "$CUR" ]; then echo "Rancher ist bereits auf ${TARGET}."; exit 0; fi
if ! helm show chart "${REPO}/rancher" --version "$TARGET" > /dev/null 2>&1; then
  echo "FEHLER: Version ${TARGET} gibt es in ${REPO} nicht."; exit 1
fi

# Upgrade-Pfad: kein Downgrade, keine Minor-Version überspringen
cmin=$(echo "$CUR" | cut -d. -f2); tmin=$(echo "$TARGET" | cut -d. -f2)
if [ "$tmin" -lt "$cmin" ]; then echo "FEHLER: Downgrade von ${CUR} auf ${TARGET} wird nicht unterstützt."; exit 1; fi
if [ $((tmin - cmin)) -gt 1 ] && [ "${FORCE:-0}" != "1" ]; then
  echo "FEHLER: ${CUR} -> ${TARGET} überspringt eine Minor-Version. Rancher bitte Minor für Minor aktualisieren"
  echo "        (z.B. erst auf die neueste 2.$((cmin + 1)).x). Mit FORCE=1 trotzdem ausführen."
  exit 1
fi
echo "Chart ${TARGET} erlaubt Kubernetes: $(helm show chart "${REPO}/rancher" --version "$TARGET" | awk -F': ' '/^kubeVersion:/{print $2}')"

# Sicherung
B=/root/rancher-upgrade-backup-$(date +%Y%m%d-%H%M%S)
mkdir -p "$B"; chmod 700 "$B"
helm get values rancher -n cattle-system -o yaml > "$B/helm-values.yaml"
kubectl get settings.management.cattle.io -o yaml > "$B/settings.yaml" 2> /dev/null || true
echo "Sicherung der Helm-Werte und Settings: $B"

if [ -f /root/rancher-values.yaml ]; then VALS=(--values /root/rancher-values.yaml); else VALS=(--reuse-values); fi

echo "Prüflauf (dry-run) ..."
helm upgrade rancher "${REPO}/rancher" -n cattle-system --version "$TARGET" "${VALS[@]}" --dry-run > /dev/null

echo "Upgrade ${CUR} -> ${TARGET} läuft (bis zu 20 Minuten) ..."
helm upgrade rancher "${REPO}/rancher" -n cattle-system --version "$TARGET" "${VALS[@]}" --wait --timeout 20m
kubectl -n cattle-system rollout status deploy/rancher --timeout=15m
sed -i "s/^RANCHER_VERSION=.*/RANCHER_VERSION='${TARGET}'/" /etc/rqs/env
echo "FERTIG: Rancher läuft jetzt mit ${TARGET}."
echo "Hinweis: Die Agents im Downstream-Cluster aktualisiert Rancher in den nächsten Minuten selbst."
EOF
  if [ -n "$target" ]; then
    echo "Für neue Builds 'rancher_version' in terraform/terraform.tfvars passend setzen."
    url_check
  fi
}

# VMs mit dem KVM-Host starten und beim Herunterfahren sauber stoppen (lokal auf dem KVM-Host, als root)
autostart() {
  local vm svc f=/etc/sysconfig/libvirt-guests
  if ! command -v virsh > /dev/null 2>&1; then
    echo "virsh nicht gefunden. 'autostart' muss auf dem KVM-Host selbst laufen." >&2
    return 1
  fi
  if [ "$(id -u)" != "0" ]; then echo "Bitte als root ausführen." >&2; return 1; fi

  echo "== libvirt-Dienste beim Booten starten (nicht nur per Socket)"
  if systemctl list-unit-files virtqemud.service > /dev/null 2>&1 && systemctl list-unit-files virtqemud.service | grep -q virtqemud; then
    for svc in virtqemud virtnetworkd virtstoraged virtproxyd; do
      systemctl list-unit-files "${svc}.service" | grep -q "$svc" && systemctl enable "${svc}.service" && echo "   ${svc}.service aktiviert"
    done
  elif systemctl list-unit-files libvirtd.service | grep -q libvirtd; then
    systemctl enable libvirtd.service && echo "   libvirtd.service aktiviert"
  fi

  echo "== Netz und Storage-Pool automatisch starten"
  virsh -c qemu:///system net-autostart default > /dev/null && echo "   Netz 'default'"
  virsh -c qemu:///system pool-autostart "${STORAGE_POOL}" > /dev/null && echo "   Pool '${STORAGE_POOL}'"

  echo "== VMs automatisch starten"
  for vm in $(virsh -c qemu:///system list --all --name | grep '^rqs-'); do
    virsh -c qemu:///system autostart "$vm" > /dev/null && echo "   ${vm}"
  done

  echo "== VMs beim Herunterfahren des Hosts sauber stoppen (libvirt-guests)"
  if systemctl list-unit-files libvirt-guests.service | grep -q libvirt-guests; then
    touch "$f"
    for kv in ON_BOOT=ignore ON_SHUTDOWN=shutdown SHUTDOWN_TIMEOUT=300 PARALLEL_SHUTDOWN=6; do
      if grep -q "^${kv%%=*}=" "$f"; then sed -i "s/^${kv%%=*}=.*/${kv}/" "$f"; else echo "$kv" >> "$f"; fi
    done
    systemctl enable libvirt-guests.service > /dev/null 2>&1 && echo "   libvirt-guests aktiviert (Herunterfahren statt hartem Stopp, max. 300 s)"
  else
    echo "   libvirt-guests.service nicht vorhanden. VMs werden beim Herunterfahren hart gestoppt."
  fi

  echo "== Status"
  virsh -c qemu:///system list --all --autostart | grep -E 'Name|rqs-' || true
}

usage() {
  cat << 'EOF'
Verwendung: ./qs.sh <befehl>

  check        KVM-Host prüfen (libvirt-Socket, Pool, Netz, SSH-Key, tfvars)
  up           VMs anlegen (terraform init + apply); danach richten sich die VMs selbst ein
  status       Fortschritt des Bootstraps auf allen VMs anzeigen
  diag [IP]    Diagnose: Bootstrap, Dienste, API-Ports, Ingress (HTTPS-Test), Log, Pods, Helm
  url          Rancher-URL alle 10s prüfen, bis sie online ist
  url --watch  Rancher-URL dauerhaft beobachten (INTERVAL=5 für 5s)
  kubectl-access  kubectl für den SSH-Benutzer (rancher) auf laufenden VMs einrichten
  import       Downstream-Cluster erneut in Rancher importieren (auf cp-1) und Agent-Status zeigen
  dns-fix      Rancher-Hostname per CoreDNS fest auflösen (Router blockiert private IPs) + Agent neu starten
  rancher-upgrade [VERSION|latest]  Rancher aktualisieren (ohne Version: verfügbare Versionen anzeigen)
  autostart    VMs mit dem KVM-Host starten und beim Herunterfahren sauber stoppen (auf dem Host, als root)
  cni-cleanup [IP|all]  "no IP addresses available": iptables nachinstallieren, verwaiste
                   Pod-IPs freigeben, Traefik/hängende Pods neu starten (Standard: Rancher-Node)
  kubeconfig   Kubeconfigs von cp-1 und Rancher-Node ins Repo-Verzeichnis holen
  output       Terraform-Outputs (Rancher-URL, IPs)
  plan         terraform plan
  down         alles löschen (terraform destroy)
  tf <args>    beliebiger Terraform-Befehl, z.B. ./qs.sh tf state list

Umgebungsvariablen:
  TF_IMAGE  Terraform-Container-Image (Podman), Standard docker.io/hashicorp/terraform:latest
  TF_BIN    eigenes Terraform/OpenTofu-Binary erzwingen
  SSH_KEY   privater SSH-Key für status/kubeconfig
  STORAGE_POOL  Storage-Pool für check/autostart (Standard: images)
  YES=1     rancher-upgrade ohne Rückfrage
  FORCE=1   rancher-upgrade darf eine Minor-Version überspringen
EOF
}

case "${1:-help}" in
  check) check ;;
  init) tf init ;;
  up | apply) shift; tf init -input=false && tf apply "$@" ;;
  plan) tf init -input=false && tf plan ;;
  down | destroy) shift; tf destroy "$@" ;;
  output) tf output ;;
  status) status ;;
  kubeconfig) kubeconfig ;;
  diag) shift; diag "$@" ;;
  url) shift; url_check "$@" ;;
  kubectl-access) kubectl_access ;;
  import) import_cluster ;;
  dns-fix) dns_fix ;;
  cni-cleanup) shift; cni_cleanup "$@" ;;
  rancher-upgrade) shift; rancher_upgrade "$@" ;;
  autostart) autostart ;;
  tf) shift; tf "$@" ;;
  *) usage ;;
esac
