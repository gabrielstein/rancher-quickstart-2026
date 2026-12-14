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

usage() {
  cat << 'EOF'
Verwendung: ./qs.sh <befehl>

  check        KVM-Host prüfen (libvirt-Socket, Pool, Netz, SSH-Key, tfvars)
  up           VMs anlegen (terraform init + apply); danach richten sich die VMs selbst ein
  status       Fortschritt des Bootstraps auf allen VMs anzeigen
  kubeconfig   Kubeconfigs von cp-1 und Rancher-Node ins Repo-Verzeichnis holen
  output       Terraform-Outputs (Rancher-URL, IPs)
  plan         terraform plan
  down         alles löschen (terraform destroy)
  tf <args>    beliebiger Terraform-Befehl, z.B. ./qs.sh tf state list

Umgebungsvariablen:
  TF_IMAGE  Terraform-Container-Image (Podman), Standard docker.io/hashicorp/terraform:latest
  TF_BIN    eigenes Terraform/OpenTofu-Binary erzwingen
  SSH_KEY   privater SSH-Key für status/kubeconfig
  STORAGE_POOL  Storage-Pool für ./qs.sh check (Standard: images)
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
  tf) shift; tf "$@" ;;
  *) usage ;;
esac
