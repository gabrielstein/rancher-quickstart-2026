############################################
# Bootstrap per cloud-init (kein Ansible nötig)
#
# Terraform schreibt pro VM eine Datei /etc/rqs/env und das Skript
# scripts/bootstrap.sh in die cloud-init-ISO. Die VM richtet sich beim
# ersten Start selbst ein (RKE2, Rancher, Import in Rancher).
############################################

resource "random_password" "downstream_token" {
  length  = 48
  special = false
}

resource "random_password" "rancher_token" {
  length  = 48
  special = false
}

locals {
  cp_first_ip = cidrhost(var.network_cidr, var.ip_range_start + 1)
  all_hosts   = join(";", [for name, n in local.nodes : "${n.ip} ${name}"])
  cp_tls_sans = join(" ", flatten([for name, n in local.controlplanes : [n.ip, name]]))

  # Gleiche Schlüssel für alle VMs; nicht benötigte Werte bleiben leer
  node_env = {
    for name, n in local.nodes : name => {
      NODE_NAME           = name
      SSH_USER            = var.ssh_user
      NODE_IP             = n.ip
      ROLE                = n.role == "worker" ? "agent" : "server"
      IS_RANCHER          = n.role == "rancher" ? "1" : "0"
      DO_IMPORT           = (n.role == "controlplane" && n.idx == 0) ? "1" : "0"
      ALL_HOSTS           = local.all_hosts
      RKE2_TOKEN          = n.role == "rancher" ? random_password.rancher_token.result : random_password.downstream_token.result
      RKE2_CHANNEL        = var.rke2_channel
      RKE2_VERSION        = var.rke2_version
      CP_TAINT            = n.role == "controlplane" ? tostring(var.controlplane_taint) : "false"
      TLS_SANS            = n.role == "rancher" ? "${n.ip} ${name}" : local.cp_tls_sans
      JOIN_SERVER_IP      = (n.role == "worker" || (n.role == "controlplane" && n.idx > 0)) ? local.cp_first_ip : ""
      WAIT_FOR_IP         = (n.role == "controlplane" && n.idx > 0) ? cidrhost(var.network_cidr, var.ip_range_start + n.idx) : ""
      RANCHER_EDITION     = var.rancher_edition
      PRIME_REGISTRY      = var.prime_registry
      PRIME_ARTIFACTS_URL = var.prime_artifacts_url

      # Rancher-Zugang: Rancher-Node (Installation) und cp-1 (Import)
      RANCHER_IP             = local.rancher_ip
      RANCHER_HOSTNAME       = local.rancher_hostname
      RANCHER_ADMIN_PASSWORD = (n.role == "rancher" || (n.role == "controlplane" && n.idx == 0)) ? var.rancher_admin_password : ""
      CLUSTER_NAME           = var.downstream_cluster_name

      # Nur Rancher-Node
      RANCHER_VERSION                 = n.role == "rancher" ? var.rancher_version : ""
      CERT_MANAGER_VERSION            = n.role == "rancher" ? var.cert_manager_version : ""
      RANCHER_INGRESS_CLASS           = n.role == "rancher" ? var.rancher_ingress_class : ""
      RANCHER_PRIME_CHART_REPO        = n.role == "rancher" ? var.rancher_prime_chart_repo : ""
      RANCHER_PRIME_REPO_USERNAME     = n.role == "rancher" ? var.rancher_prime_repo_username : ""
      RANCHER_PRIME_REPO_PASSWORD     = n.role == "rancher" ? var.rancher_prime_repo_password : ""
      RANCHER_PRIME_REGISTRATION_CODE = n.role == "rancher" ? var.rancher_prime_registration_code : ""
      RANCHER_COMMUNITY_CHART_REPO    = "https://releases.rancher.com/server-charts/stable"
    }
  }

  # Shell-sichere KEY='wert' Zeilen
  node_env_file = {
    for name, e in local.node_env : name => join("\n", concat(
      [for k in sort(keys(e)) : "${k}='${replace(e[k], "'", "'\\''")}'"],
      [""]
    ))
  }
}
