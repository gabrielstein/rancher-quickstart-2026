# rancher-quickstart-2026

Quickstart für **SUSE Rancher Prime** (oder Rancher Community) auf **KVM** mit **Terraform** und **Ansible**, angelehnt an [rancher/quickstart](https://github.com/rancher/quickstart).

Ein einziges `terraform apply` erstellt:

| VM | Rolle | IP (Standard) | RAM | Disk | OS |
|---|---|---|---|---|---|
| `rqs-rancher` | Rancher-Management (Single-Node RKE2 + Rancher) | 192.168.2.60 | 8 GB | 20 GB | openSUSE Leap 16.0 |
| `rqs-cp-1..3` | Downstream RKE2: etcd + Control Plane | 192.168.2.61–63 | 8 GB | 20 GB | openSUSE Leap 16.0 |
| `rqs-worker-1..2` | Downstream RKE2: Worker | 192.168.2.64–65 | 8 GB | 20 GB | openSUSE Leap 16.0 |

Die IPs .66–.70 bleiben als Reserve frei (z. B. für zusätzliche Worker). Anschließend wird der 3+2-Cluster automatisch in Rancher **importiert** und ist dort verwaltbar.

```
                 LAN 192.168.2.0/24 (KVM-Host, Bridge br0)    
 ┌───────────────────────────────────────────────────────────────────┐
 │  rqs-rancher ── RKE2 (1 Node) ── cert-manager ── Rancher Prime    │
 │        │  verwaltet (Import)                                      │
 │        ▼                                                          │
 │  RKE2 Downstream:  rqs-cp-1  rqs-cp-2  rqs-cp-3                   │
 │                    rqs-worker-1  rqs-worker-2                     │
 └───────────────────────────────────────────────────────────────────┘
```

## Aufbau des Repos

```
.
├── terraform/                 # VMs, Netz, Disks, cloud-init auf KVM (dmacvicar/libvirt)
│   ├── variables.tf           # ALLE Einstellungen inkl. Rancher-Prime-Key
│   ├── terraform.tfvars.example
│   ├── main.tf  ansible.tf  outputs.tf  versions.tf
│   └── templates/             # cloud-init + Netzwerk-Konfiguration
├── ansible/
│   ├── site.yml               # Ablauf: OS → RKE2 → Rancher → Import
│   └── roles/                 # common, rke2_install, rke2_server, rke2_agent, rancher, rancher_import
├── Makefile
└── README.md
```

## Voraussetzungen

Auf dem Rechner, auf dem du Terraform ausführst (idealerweise der KVM-Host selbst):

- KVM/libvirt läuft (`virsh list --all` funktioniert), Storage-Pool `default` existiert
- Terraform ≥ 1.5 (oder OpenTofu)
- Ansible-core ≥ 2.16 (`pip install ansible-core`)
- SSH-Key-Paar, Standard: `~/.ssh/id_ed25519(.pub)` (`ssh-keygen -t ed25519`)
- Ressourcen: **48 GB RAM** und ca. **120 GB** Platz im Storage-Pool (Disks sind Thin-Provisioned)
- Eine Linux-Bridge auf dem KVM-Host (Standard `br0`), die am LAN 192.168.2.0/24 hängt (siehe unten)
- Die IPs **192.168.2.60–70** sind im LAN frei und liegen **außerhalb des DHCP-Bereichs** deines Routers
- Internetzugang aus dem LAN (Images, RKE2, Helm-Charts, sslip.io-DNS)

Für **Rancher Prime** zusätzlich:

- Aktive Rancher-Prime-Subscription und **Registrierungscode** aus dem [SUSE Customer Center](https://scc.suse.com) → *My Organizations* → deine Organisation → Registrierungscode der Rancher-Prime-Subscription

## Quickstart

```bash
git clone https://github.com/gabrielstein/rancher-quickstart-2026.git
cd rancher-quickstart-2026

cp terraform/terraform.tfvars.example terraform/terraform.tfvars
vi terraform/terraform.tfvars      # Prime-Key + Admin-Passwort eintragen

make up                            # = terraform init + terraform apply
```

Die Laufzeit liegt je nach Leitung bei ca. 20–30 Minuten. Am Ende zeigt Terraform:

```
rancher_url = "https://rancher.192.168.2.60.sslip.io"
nodes = { "rqs-cp-1" = "controlplane - 192.168.2.61", ... }
```

Öffne die `rancher_url` im Browser (Zertifikat ist selbstsigniert), melde dich mit **admin** und deinem `rancher_admin_password` an. Unter *Cluster Management* siehst du `local` (Rancher selbst) und `quickstart-rke2` (3 CP + 2 Worker).

Da die VMs direkt im LAN hängen, erreichst du Rancher von jedem Rechner im Netz 192.168.2.0/24.

## Netzwerk: Bridge `br0` auf dem KVM-Host

Die VMs bekommen per cloud-init feste IPs und hängen über die Bridge direkt im LAN. Falls dein Host noch keine Bridge hat, z. B. mit NetworkManager (Interface-Name `enp3s0` anpassen):

```bash
nmcli con add type bridge ifname br0 con-name br0 ipv4.method auto
nmcli con add type bridge-slave ifname enp3s0 master br0
nmcli con down "Wired connection 1"; nmcli con up br0
```

Die Host-IP wandert dabei auf `br0`. Mach das am besten über die lokale Konsole, nicht über SSH.

Ohne Bridge geht es auch mit `network_mode = "nat"`. Dann legt Terraform ein eigenes libvirt-NAT-Netz an. Wähle dafür ein anderes Netz als dein LAN (z. B. `network_cidr = "192.168.150.0/24"`), sonst kollidieren die Routen.

## Rancher Prime Key eintragen (VARS-Stelle)

Alles steht in `terraform/terraform.tfvars` (Definition in `terraform/variables.tf`):

```hcl
rancher_edition                 = "prime"
rancher_prime_registration_code = "DEIN-SCC-REGISTRIERUNGSCODE"
rancher_admin_password          = "MindestensZwoelfZeichen!"
```

Was im Prime-Modus passiert:

| Komponente | Prime-Einstellung |
|---|---|
| Rancher Helm-Chart | aus `rancher_prime_chart_repo` (Repo `rancher-prime`) |
| Registrierung | `registration.enabled=true` + `registration.regCode` → Rancher registriert sich beim SCC (Status unter *Global Settings → Registration*) |
| Container-Images | `systemDefaultRegistry` bzw. RKE2 `system-default-registry` = `registry.rancher.com` |
| RKE2-Binaries | aus `prime_artifacts_url`, falls gesetzt, sonst öffentliche Binaries |

Wenn dein Prime-Helm-Repo bzw. die Prime-Artifacts Login verlangen (URLs stehen in der Prime-only-Doku im SCC):

```hcl
rancher_prime_chart_repo    = "https://..."
rancher_prime_repo_username = "scc-user"
rancher_prime_repo_password = "scc-passwort"
prime_artifacts_url         = "https://..."
```

Ohne Key (`rancher_prime_registration_code = ""`) wird Prime trotzdem installiert. Die Registrierung kannst du später in der UI unter *Global Settings → Registration* nachholen.

**Community statt Prime:** `rancher_edition = "community"`. Dann kommen Rancher aus `releases.rancher.com/server-charts/stable` und die Images von Docker Hub.

> `terraform.tfvars` und die generierte `ansible/inventory/group_vars/all/terraform.yml` enthalten Secrets und sind in `.gitignore`. Alternativ per Umgebungsvariable: `export TF_VAR_rancher_prime_registration_code=...`

## Wichtige Variablen

| Variable | Standard | Beschreibung |
|---|---|---|
| `libvirt_uri` | `qemu:///system` | KVM-Host, remote z. B. `qemu+ssh://root@host/system` |
| `storage_pool` | `default` | libvirt-Pool für Disks |
| `image_url` | openSUSE Leap 16.0 Minimal-VM Cloud | qcow2 mit cloud-init |
| `network_mode` | `bridge` | `bridge` (LAN über `bridge_name`) oder `nat` |
| `bridge_name` | `br0` | Bridge auf dem KVM-Host |
| `network_cidr` | `192.168.2.0/24` | Netz der VMs |
| `network_gateway` / `dns_servers` | `192.168.2.1` | Gateway und DNS der VMs |
| `ip_range_start` / `ip_range_end` | `60` / `70` | IP-Bereich: Rancher = Start, dann CP, dann Worker |
| `controlplane_count` / `worker_count` | `3` / `2` | Downstream-Topologie |
| `vm_memory_mb` / `vm_disk_gb` / `vm_vcpu` | `8192` / `20` / `2` | Größe jeder VM |
| `rke2_channel` / `rke2_version` | `stable` / leer | RKE2-Version (Downstream und Rancher-Node) |
| `rancher_version` / `cert_manager_version` | leer (neueste) | Chart-Versionen pinnen |
| `rancher_hostname` | `rancher.<IP>.sslip.io` | FQDN der UI |
| `controlplane_taint` | `true` | Workloads nur auf Workern |
| `run_ansible` | `true` | `false` = nur VMs bauen, Ansible später mit `make ansible` |

## Zugriff auf die Cluster

Ansible legt die Kubeconfigs im Repo-Root ab:

```bash
export KUBECONFIG=$PWD/kubeconfig-controlplane.yaml   # Downstream 3+2
kubectl get nodes -o wide

export KUBECONFIG=$PWD/kubeconfig-rancher.yaml        # Rancher local-Cluster
kubectl -n cattle-system get pods
```

SSH auf die Nodes: `ssh rancher@192.168.2.61` (Benutzer über `ssh_user` änderbar).

## Nützliche Befehle

```bash
make plan       # Änderungen ansehen
make ansible    # nur Ansible erneut laufen lassen (idempotent)
make output     # URL und IPs anzeigen
make down       # alles wieder löschen (VMs, Disks, ggf. NAT-Netz)
```

## Troubleshooting

- **`Permission denied` beim Start der VMs (Ubuntu/Debian-Host mit AppArmor):** in `/etc/libvirt/qemu.conf` `security_driver = "none"` setzen und `systemctl restart libvirtd`.
- **VM bootet nicht / Kernel-Panic:** Leap 16 benötigt x86-64-v2. Die VMs nutzen `host-passthrough`, der Host-CPU muss das unterstützen. Alternativ `image_url` auf ein Leap-15.6-Cloud-Image setzen.
- **Rancher-UI nicht erreichbar:** `kubectl -n cattle-system get ingress,pods` auf dem Rancher-Node prüfen. Falls dein RKE2 Traefik statt ingress-nginx nutzt und die Ingress ohne Klasse nicht annimmt, in `ansible/inventory/group_vars/all/defaults.yml` `rancher_ingress_class` setzen (z. B. `traefik` oder `nginx`) und `make ansible` ausführen.
- **Helm-Fehler „chart requires kubeVersion …“:** Die RKE2-Version ist neuer als die von Rancher unterstützte. `rke2_version` auf eine Version aus der [Rancher Support Matrix](https://www.suse.com/suse-rancher/support-matrix/) setzen.
- **SELinux:** openSUSE Leap 16 nutzt SELinux. Für den Quickstart wird es auf `permissive` gesetzt (RKE2 per Tarball). Für Produktion `rke2-selinux` einsetzen und wieder `enforcing` schalten.
- **Prime-Registrierung prüfen:** `kubectl -n cattle-scc-system get secrets` auf dem Rancher-Node oder in der UI unter *Global Settings → Registration*.

## Hinweise

- Das ist ein **Quickstart für Lab und Test**: selbstsignierte Zertifikate, ein Rancher-Node ohne HA, SELinux permissive. Für Produktion: Rancher auf 3 Nodes, echte Zertifikate und Load-Balancer.
- Getestete Komponenten: Terraform-Provider `dmacvicar/libvirt` ~> 0.8.3 (die 0.9-Reihe hat ein anderes Schema).
