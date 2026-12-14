output "rancher_url" {
  description = "URL der Rancher-UI (Benutzer: admin)."
  value       = "https://${local.rancher_hostname}"
}

output "rancher_edition" {
  value = var.rancher_edition
}

output "nodes" {
  description = "Alle VMs mit Rolle und IP."
  value       = { for name, n in local.nodes : name => "${n.role} - ${n.ip}" }
}

output "ssh_example" {
  value = "ssh ${var.ssh_user}@${values(local.controlplanes)[0].ip}"
}

output "kubeconfig_files" {
  description = "Kubeconfigs, die Ansible ins Repo-Root kopiert."
  value = {
    downstream = abspath("${path.module}/../kubeconfig-controlplane.yaml")
    rancher    = abspath("${path.module}/../kubeconfig-rancher.yaml")
  }
}
