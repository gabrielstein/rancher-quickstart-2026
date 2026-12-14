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

output "next_steps" {
  value = <<-EOT
    Die VMs richten sich jetzt selbst ein (RKE2 + Rancher, ca. 20-30 Minuten).
    Fortschritt:  ./qs.sh status
    Log einer VM: ssh ${var.ssh_user}@${local.cp_first_ip} sudo tail -f /var/log/rqs-bootstrap.log
    Kubeconfigs:  ./qs.sh kubeconfig
  EOT
}

# Für qs.sh
output "node_ips" {
  value = join(" ", [for name, n in local.nodes : n.ip])
}

output "ssh_user" {
  value = var.ssh_user
}

output "first_controlplane_ip" {
  value = local.cp_first_ip
}

output "rancher_ip" {
  value = local.rancher_ip
}
