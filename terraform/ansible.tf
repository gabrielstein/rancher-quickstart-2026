############################################
# Secrets / Tokens
############################################

resource "random_password" "downstream_token" {
  length  = 48
  special = false
}

resource "random_password" "rancher_token" {
  length  = 48
  special = false
}

############################################
# Ansible-Inventory (wird generiert, nicht einchecken)
############################################

locals {
  ansible_dir = abspath("${path.module}/../ansible")

  host_entries = {
    for name, n in local.nodes : name => {
      ansible_host = n.ip
      node_ip      = n.ip
    }
  }

  inventory = {
    all = {
      vars = {
        ansible_user                 = var.ssh_user
        ansible_ssh_private_key_file = pathexpand(var.ssh_private_key_path)
        ansible_ssh_common_args      = "-o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null"
        ansible_python_interpreter   = "/usr/bin/python3"
      }
      children = {
        controlplane = { hosts = { for k, _ in local.controlplanes : k => local.host_entries[k] } }
        workers      = { hosts = { for k, _ in local.workers : k => local.host_entries[k] } }
        rancher      = { hosts = { for k, _ in local.rancher : k => local.host_entries[k] } }
        downstream   = { children = { controlplane = {}, workers = {} } }
      }
    }
  }

  ansible_vars = {
    rancher_edition                 = var.rancher_edition
    rancher_prime_registration_code = var.rancher_prime_registration_code
    rancher_prime_chart_repo        = var.rancher_prime_chart_repo
    rancher_prime_repo_username     = var.rancher_prime_repo_username
    rancher_prime_repo_password     = var.rancher_prime_repo_password
    prime_registry                  = var.prime_registry
    prime_artifacts_url             = var.prime_artifacts_url
    rancher_version                 = var.rancher_version
    cert_manager_version            = var.cert_manager_version
    rancher_hostname                = local.rancher_hostname
    rancher_admin_password          = var.rancher_admin_password
    rke2_channel                    = var.rke2_channel
    rke2_version                    = var.rke2_version
    downstream_cluster_name         = var.downstream_cluster_name
    downstream_cp_taint             = var.controlplane_taint
    downstream_rke2_token           = random_password.downstream_token.result
    rancher_rke2_token              = random_password.rancher_token.result
  }
}

resource "local_file" "inventory" {
  filename        = "${local.ansible_dir}/inventory/hosts.yml"
  content         = yamlencode(local.inventory)
  file_permission = "0644"
}

resource "local_sensitive_file" "ansible_vars" {
  filename        = "${local.ansible_dir}/inventory/group_vars/all/terraform.yml"
  content         = yamlencode(local.ansible_vars)
  file_permission = "0600"
}

############################################
# Ansible ausführen
############################################

resource "null_resource" "ansible" {
  count = var.run_ansible ? 1 : 0

  triggers = {
    vms       = join(",", [for d in libvirt_domain.vm : d.id])
    inventory = sha256(local_file.inventory.content)
    vars      = sha256(local_sensitive_file.ansible_vars.content)
  }

  provisioner "local-exec" {
    working_dir = local.ansible_dir
    command     = "ansible-galaxy collection install -r requirements.yml && ansible-playbook site.yml"
    environment = {
      ANSIBLE_CONFIG = "${local.ansible_dir}/ansible.cfg"
    }
  }

  depends_on = [libvirt_domain.vm, local_file.inventory, local_sensitive_file.ansible_vars]
}
