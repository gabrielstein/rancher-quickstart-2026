############################################
# KVM / libvirt
############################################

variable "libvirt_uri" {
  description = "Verbindung zum KVM-Host (lokal oder z.B. qemu+ssh://user@kvm-host/system)."
  type        = string
  default     = "qemu:///system"
}

variable "storage_pool" {
  description = "Vorhandener libvirt Storage-Pool für die VM-Disks."
  type        = string
  default     = "default"
}

variable "prefix" {
  description = "Präfix für alle VM-, Netzwerk- und Volume-Namen."
  type        = string
  default     = "rqs"
}

variable "image_url" {
  description = "openSUSE Cloud-Image (qcow2, mit cloud-init). Kann auch ein lokaler Pfad sein."
  type        = string
  default     = "https://download.opensuse.org/distribution/leap/16.0/appliances/Leap-16.0-Minimal-VM.x86_64-Cloud.qcow2"
}

############################################
# Netzwerk
############################################

variable "network_mode" {
  description = "\"bridge\" = VMs direkt im LAN über eine Host-Bridge, \"nat\" = eigenes libvirt-NAT-Netz."
  type        = string
  default     = "bridge"

  validation {
    condition     = contains(["bridge", "nat"], var.network_mode)
    error_message = "network_mode muss \"bridge\" oder \"nat\" sein."
  }
}

variable "libvirt_network_name" {
  description = "Vorhandenes libvirt-Netz (forward mode=bridge), an das die VMs angehängt werden (nur network_mode = bridge). Leer = direkt an bridge_name."
  type        = string
  default     = "default"
}

variable "bridge_name" {
  description = "Linux-Bridge auf dem KVM-Host. Nur genutzt, wenn libvirt_network_name leer ist."
  type        = string
  default     = "br0"
}

variable "network_cidr" {
  description = "Netz der VMs."
  type        = string
  default     = "192.168.2.0/24"
}

variable "network_gateway" {
  description = "Default-Gateway der VMs (bridge-Modus). Im nat-Modus immer die .1 des Netzes."
  type        = string
  default     = "192.168.2.1"
}

variable "dns_servers" {
  description = "DNS-Server der VMs. Leer = Gateway."
  type        = list(string)
  default     = ["192.168.2.1"]
}

variable "ip_range_start" {
  description = "Letztes Oktett der ersten VM-IP (Rancher), danach Control Plane und Worker fortlaufend."
  type        = number
  default     = 60
}

variable "ip_range_end" {
  description = "Letztes Oktett der höchsten erlaubten VM-IP."
  type        = number
  default     = 70
}

variable "network_domain" {
  description = "DNS-Domain im libvirt-Netz."
  type        = string
  default     = "rqs.local"
}

############################################
# VMs
############################################

variable "controlplane_count" {
  description = "Anzahl der Control-Plane-Nodes (etcd + control plane) im Downstream-Cluster."
  type        = number
  default     = 3
}

variable "worker_count" {
  description = "Anzahl der Worker-Nodes im Downstream-Cluster."
  type        = number
  default     = 2
}

variable "vm_memory_mb" {
  description = "RAM pro VM in MB."
  type        = number
  default     = 8192
}

variable "vm_vcpu" {
  description = "vCPUs pro VM."
  type        = number
  default     = 2
}

variable "vm_disk_gb" {
  description = "Disk-Größe pro VM in GB."
  type        = number
  default     = 20
}

variable "ssh_user" {
  description = "Benutzer, den cloud-init in jeder VM anlegt."
  type        = string
  default     = "rancher"
}

variable "ssh_public_key_path" {
  description = "Öffentlicher SSH-Key für den Zugriff auf die VMs."
  type        = string
  default     = "~/.ssh/id_ed25519.pub"
}

variable "ssh_private_key_path" {
  description = "Privater SSH-Key, den Ansible verwendet."
  type        = string
  default     = "~/.ssh/id_ed25519"
}

############################################
# Kubernetes / RKE2
############################################

variable "rke2_channel" {
  description = "RKE2 Release-Channel (stable, latest, v1.xx). Wird ignoriert, wenn rke2_version gesetzt ist."
  type        = string
  default     = "stable"
}

variable "rke2_version" {
  description = "Feste RKE2-Version, z.B. v1.33.6+rke2r1. Leer = rke2_channel verwenden."
  type        = string
  default     = ""
}

variable "downstream_cluster_name" {
  description = "Name, unter dem der 3+2-Cluster in Rancher importiert wird."
  type        = string
  default     = "quickstart-rke2"
}

variable "controlplane_taint" {
  description = "Control-Plane-Nodes tainten, damit Workloads nur auf den Workern laufen."
  type        = bool
  default     = true
}

############################################
# Rancher
############################################

variable "rancher_edition" {
  description = "\"prime\" (SUSE Rancher Prime) oder \"community\"."
  type        = string
  default     = "prime"

  validation {
    condition     = contains(["prime", "community"], var.rancher_edition)
    error_message = "rancher_edition muss \"prime\" oder \"community\" sein."
  }
}

variable "rancher_prime_registration_code" {
  description = "Rancher Prime Registrierungscode (Key) aus dem SUSE Customer Center. Leer = Registrierung später in der UI."
  type        = string
  default     = ""
  sensitive   = true
}

variable "rancher_prime_chart_repo" {
  description = "Helm-Repo für Rancher Prime (URL aus der Prime-Dokumentation)."
  type        = string
  default     = "https://charts.rancher.com/server-charts/prime"
}

variable "rancher_prime_repo_username" {
  description = "Optional: SCC-Benutzer, falls das Prime Helm-Repo Authentifizierung verlangt."
  type        = string
  default     = ""
  sensitive   = true
}

variable "rancher_prime_repo_password" {
  description = "Optional: SCC-Passwort/Token, falls das Prime Helm-Repo Authentifizierung verlangt."
  type        = string
  default     = ""
  sensitive   = true
}

variable "prime_registry" {
  description = "Container-Registry für Prime-Images."
  type        = string
  default     = "registry.rancher.com"
}

variable "prime_artifacts_url" {
  description = "Optional: Prime Artifacts URL für RKE2-Binaries (aus der Prime-Dokumentation, ohne /rke2). Leer = öffentliche RKE2-Binaries, Images trotzdem aus prime_registry."
  type        = string
  default     = ""
}

variable "rancher_version" {
  description = "Rancher Helm-Chart-Version, z.B. 2.13.1. Leer = neueste."
  type        = string
  default     = ""
}

variable "cert_manager_version" {
  description = "cert-manager Helm-Chart-Version, z.B. v1.19.1. Leer = neueste."
  type        = string
  default     = ""
}

variable "rancher_hostname" {
  description = "FQDN der Rancher-UI. Leer = rancher.<IP>.sslip.io."
  type        = string
  default     = ""
}

variable "rancher_admin_password" {
  description = "Passwort für den Rancher-Benutzer admin (mindestens 12 Zeichen)."
  type        = string
  sensitive   = true

  validation {
    condition     = length(var.rancher_admin_password) >= 12
    error_message = "rancher_admin_password muss mindestens 12 Zeichen lang sein."
  }
}

############################################
# Ablauf
############################################

variable "run_ansible" {
  description = "Ansible nach dem Anlegen der VMs automatisch ausführen."
  type        = bool
  default     = true
}
