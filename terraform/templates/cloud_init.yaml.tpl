#cloud-config
hostname: ${hostname}
fqdn: ${hostname}.${domain}
preserve_hostname: false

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

write_files:
  - path: /etc/rqs/env
    permissions: "0600"
    encoding: b64
    content: ${env_b64}
  - path: /usr/local/sbin/rqs-bootstrap.sh
    permissions: "0755"
    encoding: b64
    content: ${bootstrap_b64}
  - path: /etc/systemd/system/rqs-bootstrap.service
    permissions: "0644"
    content: |
      [Unit]
      Description=rancher-quickstart-2026 Bootstrap (RKE2 / Rancher)
      Wants=network-online.target
      After=network-online.target
      ConditionPathExists=!/var/lib/rqs-bootstrap.done

      [Service]
      Type=oneshot
      TimeoutStartSec=0
      ExecStart=/usr/local/sbin/rqs-bootstrap.sh
      StandardOutput=append:/var/log/rqs-bootstrap.log
      StandardError=append:/var/log/rqs-bootstrap.log

      [Install]
      WantedBy=multi-user.target

runcmd:
  - [systemctl, daemon-reload]
  - [systemctl, enable, rqs-bootstrap.service]
  - [systemctl, start, --no-block, rqs-bootstrap.service]
