locals {
  net_prefix_len = split("/", var.network_cidr)[1]
  is_nat         = var.network_mode == "nat"
  gateway        = local.is_nat ? cidrhost(var.network_cidr, 1) : var.network_gateway
  dns_servers    = (!local.is_nat && length(var.dns_servers) > 0) ? var.dns_servers : [local.gateway]

  # Feste IPs aus dem Bereich ip_range_start..ip_range_end (Standard: .60-.70)
  #   .60       Rancher
  #   .61-.63   Control Plane
  #   .64-.65   Worker
  #   .66-.70   frei (Reserve)
  node_count = 1 + var.controlplane_count + var.worker_count

  rancher = {
    (format("%s-rancher", var.prefix)) = { role = "rancher", idx = 0, ip = cidrhost(var.network_cidr, var.ip_range_start) }
  }
  controlplanes = {
    for i in range(var.controlplane_count) :
    format("%s-cp-%d", var.prefix, i + 1) => { role = "controlplane", idx = i, ip = cidrhost(var.network_cidr, var.ip_range_start + 1 + i) }
  }
  workers = {
    for i in range(var.worker_count) :
    format("%s-worker-%d", var.prefix, i + 1) => { role = "worker", idx = i, ip = cidrhost(var.network_cidr, var.ip_range_start + 1 + var.controlplane_count + i) }
  }

  nodes = merge(local.controlplanes, local.workers, local.rancher)

  # Deterministische MAC-Adresse aus der IP, damit cloud-init das Interface sicher findet
  macs = {
    for name, n in local.nodes : name => format("52:54:00:%02x:%02x:%02x",
      tonumber(split(".", n.ip)[1]), tonumber(split(".", n.ip)[2]), tonumber(split(".", n.ip)[3]))
  }

  rancher_ip       = values(local.rancher)[0].ip
  rancher_hostname = var.rancher_hostname != "" ? var.rancher_hostname : "rancher.${local.rancher_ip}.sslip.io"
  ssh_public_key   = trimspace(file(pathexpand(var.ssh_public_key_path)))
}

############################################
# Netzwerk
############################################

# Nur im NAT-Modus legt Terraform ein eigenes libvirt-Netz an.
# Im Bridge-Modus hängen die VMs am vorhandenen libvirt-Netz "default" (forward mode=bridge)
# bzw. direkt an einer Host-Bridge, wenn libvirt_network_name leer ist.
resource "libvirt_network" "net" {
  count = local.is_nat ? 1 : 0

  name      = "${var.prefix}-net"
  mode      = "nat"
  domain    = var.network_domain
  addresses = [var.network_cidr]
  autostart = true

  dhcp {
    enabled = true
  }

  dns {
    enabled    = true
    local_only = false
  }
}

############################################
# Disks
############################################

resource "libvirt_volume" "base" {
  name   = "${var.prefix}-opensuse-base.qcow2"
  pool   = var.storage_pool
  source = var.image_url
  format = "qcow2"

  lifecycle {
    precondition {
      condition     = var.ip_range_start + local.node_count - 1 <= var.ip_range_end
      error_message = "Zu viele VMs für den IP-Bereich ip_range_start..ip_range_end."
    }
  }
}

resource "libvirt_volume" "disk" {
  for_each = local.nodes

  name           = "${each.key}.qcow2"
  pool           = var.storage_pool
  base_volume_id = libvirt_volume.base.id
  size           = var.vm_disk_gb * 1024 * 1024 * 1024
  format         = "qcow2"
}

############################################
# cloud-init
############################################

resource "libvirt_cloudinit_disk" "init" {
  for_each = local.nodes

  name = "${each.key}-cloudinit.iso"
  pool = var.storage_pool

  user_data = templatefile("${path.module}/templates/cloud_init.yaml.tpl", {
    hostname       = each.key
    domain         = var.network_domain
    ssh_user       = var.ssh_user
    ssh_public_key = local.ssh_public_key
    env_b64        = base64encode(local.node_env_file[each.key])
    bootstrap_b64  = filebase64("${path.module}/scripts/bootstrap.sh")
  })

  network_config = templatefile("${path.module}/templates/network_config.yaml.tpl", {
    mac         = local.macs[each.key]
    ip          = each.value.ip
    prefix      = local.net_prefix_len
    gateway     = local.gateway
    dns_servers = local.dns_servers
    domain      = var.network_domain
  })
}

############################################
# VMs
############################################

resource "libvirt_domain" "vm" {
  for_each = local.nodes

  name      = each.key
  memory    = var.vm_memory_mb
  vcpu      = var.vm_vcpu
  autostart = true
  cloudinit = libvirt_cloudinit_disk.init[each.key].id

  cpu {
    mode = "host-passthrough"
  }

  network_interface {
    network_id     = local.is_nat ? libvirt_network.net[0].id : null
    network_name   = (!local.is_nat && var.libvirt_network_name != "") ? var.libvirt_network_name : null
    bridge         = (!local.is_nat && var.libvirt_network_name == "") ? var.bridge_name : null
    hostname       = local.is_nat ? each.key : null
    addresses      = local.is_nat ? [each.value.ip] : null
    mac            = local.macs[each.key]
    wait_for_lease = false
  }

  disk {
    volume_id = libvirt_volume.disk[each.key].id
  }

  console {
    type        = "pty"
    target_type = "serial"
    target_port = "0"
  }

  graphics {
    type        = "vnc"
    listen_type = "address"
    autoport    = true
  }
}
