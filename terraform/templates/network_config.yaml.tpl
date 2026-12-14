version: 1
config:
  - type: physical
    name: eth0
    mac_address: "${mac}"
    subnets:
      - type: static
        address: ${ip}/${prefix}
        gateway: ${gateway}
        dns_nameservers:
          - ${gateway}
