#cloud-config
hostname: ${hostname}
fqdn: ${hostname}.${domain}
preserve_hostname: false
manage_etc_hosts: true

users:
  - name: ${ssh_user}
    gecos: Rancher Quickstart
    sudo: "ALL=(ALL) NOPASSWD:ALL"
    shell: /bin/bash
    lock_passwd: true
    ssh_authorized_keys:
      - ${ssh_public_key}

ssh_pwauth: false
disable_root: true

growpart:
  mode: auto
  devices: ["/"]
resize_rootfs: true

timezone: Europe/Berlin
