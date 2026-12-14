locals {
  net_prefix_len = split("/", var.network_cidr)[1]
  gateway        = cidrhost(var.network_cidr, 1)

  controlplanes = {
    for i in range(var.controlplane_count) :
    format("%s-cp-%d", var.prefix, i + 1) => { role = "controlplane", ip = cidrhost(var.network_cidr, 11 + i) }
  }
  workers = {
    for i in range(var.worker_count) :
    format("%s-worker-%d", var.prefix, i + 1) => { role = "worker", ip = cidrhost(var.network_cidr, 21 + i) }
  }
  rancher = {
    format("%s-rancher", var.prefix) => { role = "rancher", ip = cidrhost(var.network_cidr, 10) }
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

resource "libvirt_network" "net" {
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
  })

  network_config = templatefile("${path.module}/templates/network_config.yaml.tpl", {
    mac     = local.macs[each.key]
    ip      = each.value.ip
    prefix  = local.net_prefix_len
    gateway = local.gateway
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
    network_id     = libvirt_network.net.id
    hostname       = each.key
    mac            = local.macs[each.key]
    addresses      = [each.value.ip]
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
