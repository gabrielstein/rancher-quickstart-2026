# rancher-quickstart-2026

Quickstart für **SUSE Rancher Prime** (oder Rancher Community) auf **KVM**, angelehnt an [rancher/quickstart](https://github.com/rancher/quickstart).

- **Nur Terraform nötig, kein Ansible.** Jede VM richtet sich beim ersten Start per **cloud-init** selbst ein.
- **Läuft direkt auf SL Micro 6.x.** Gibt es kein `terraform`, startet `./qs.sh` Terraform automatisch als **Podman**-Container. Podman ist auf SL Micro vorinstalliert.

| VM | Rolle | IP | RAM | vCPU | Disk | OS |
|---|---|---|---|---|---|---|
| `rqs-rancher` | Rancher-Management (Single-Node RKE2 + Rancher) | 192.168.2.60 | 8 GB | 4 | 20 GB | openSUSE Leap 16.0 |
| `rqs-cp-1..3` | Downstream RKE2: etcd + Control Plane | 192.168.2.61–63 | 8 GB | 4 | 20 GB | openSUSE Leap 16.0 |
| `rqs-worker-1..2` | Downstream RKE2: Worker | 192.168.2.64–65 | 8 GB | 4 | 20 GB | openSUSE Leap 16.0 |

Die IPs .66–.70 bleiben als Reserve frei. Der 3+2-Cluster wird automatisch in Rancher **importiert** und lässt sich dort verwalten.

```
 LAN 192.168.2.0/24 (KVM-Host SL Micro, libvirt-Netz "default" im Bridge-Modus)
 ┌──────────────────────────────────────────────────────────────────────┐
 │  rqs-rancher (.60) ── RKE2 ── cert-manager ── Rancher Prime          │
 │        │ verwaltet (Import)                                          │
 │        ▼                                                             │
 │  RKE2 Downstream:  rqs-cp-1 (.61)  rqs-cp-2 (.62)  rqs-cp-3 (.63)    │
 │                    rqs-worker-1 (.64)  rqs-worker-2 (.65)            │
 └──────────────────────────────────────────────────────────────────────┘
```

## So funktioniert es

1. `./qs.sh up` startet Terraform (nativ oder per Podman).
2. Terraform legt die Disks, die cloud-init-ISOs und die 6 VMs an und ist dann nach wenigen Minuten fertig.
3. In jeder VM läuft beim ersten Start der Dienst `rqs-bootstrap` mit [`terraform/scripts/bootstrap.sh`](terraform/scripts/bootstrap.sh):
   - **Alle VMs:** Pakete, Swap aus, Kernel-Module, sysctl
   - **cp-1:** RKE2-Server starten. **cp-2** wartet auf cp-1, **cp-3** auf cp-2, sie joinen also nacheinander.
   - **Worker:** warten auf cp-1, dann RKE2-Agent
   - **Rancher-Node:** RKE2, Helm, cert-manager, Rancher Prime (mit Registrierungscode)
   - **cp-1 zum Schluss:** wartet auf Rancher, setzt die Grundeinstellungen, legt den Cluster in Rancher an und wendet das Import-Manifest an
4. Nach ca. **20–30 Minuten** ist alles fertig. Den Fortschritt siehst du mit `./qs.sh status`.

## Aufbau des Repos

```
.
├── qs.sh                         # Steuerskript: check, up, status, kubeconfig, down
├── terraform/
│   ├── variables.tf              # ALLE Einstellungen inkl. Rancher-Prime-Key
│   ├── terraform.tfvars.example
│   ├── main.tf                   # Disks, cloud-init, VMs
│   ├── bootstrap.tf              # Rollen und Parameter je VM (/etc/rqs/env)
│   ├── scripts/bootstrap.sh      # läuft IN den VMs: RKE2, Rancher, Import
│   └── templates/                # cloud-init + Netzwerk-Konfiguration
└── README.md
```

## Voraussetzungen

**KVM-Host** (getestet als Ziel: SL Micro 6.2):

- libvirt/KVM läuft und der Socket `/var/run/libvirt/libvirt-sock` existiert. Auf SL Micro muss dafür `virtproxyd` laufen, siehe unten.
- Storage-Pool `images` und libvirt-Netz `default` (Bridge-Modus ins LAN 192.168.2.0/24)
- **`podman`** (auf SL Micro vorhanden) **oder** `terraform`/`tofu` im PATH
- Ein SSH-Key für root: `ssh-keygen -t ed25519`. Er landet in den VMs, damit du dich einloggen kannst.
- Ressourcen: **48 GB RAM**, **24 vCPUs** (dürfen überbucht sein) und ca. **120 GB** im Storage-Pool (Thin-Provisioning)

**Netz:** Die IPs 192.168.2.60–70 sind frei und liegen außerhalb des DHCP-Bereichs deines Routers. Die VMs haben Internetzugang (openSUSE-Repos, RKE2, Helm-Charts, `registry.rancher.com`, sslip.io-DNS).

**Rancher Prime:** Du brauchst eine aktive Subscription und den **Registrierungscode** aus dem [SUSE Customer Center](https://scc.suse.com).

## Quickstart auf SL Micro 6.x

Alles als **root** auf dem SL-Micro-Host:

```bash
# 1. libvirt-Socket für Terraform bereitstellen (einmalig, siehe Abschnitt SL Micro)
systemctl enable --now virtproxyd.socket virtproxyd-ro.socket virtproxyd-admin.socket

# 2. Repo holen (SL Micro hat oft kein git; die Variante mit curl reicht)
cd /root
curl -L https://github.com/gabrielstein/rancher-quickstart-2026/archive/refs/heads/main.tar.gz | tar xz
cd rancher-quickstart-2026-main
#   alternativ: git clone https://github.com/gabrielstein/rancher-quickstart-2026.git

# 3. Einstellungen
cp terraform/terraform.tfvars.example terraform/terraform.tfvars
vi terraform/terraform.tfvars        # Prime-Key + Admin-Passwort eintragen

# 4. Prüfen und starten
./qs.sh check
./qs.sh up                           # fragt am Ende nach "yes"

# 5. Fortschritt ansehen (mehrmals ausführen, bis überall FERTIG steht)
./qs.sh status
```

Beim ersten `./qs.sh up` lädt Podman das Terraform-Image und Terraform das openSUSE-Image. Das dauert einen Moment.

Danach im Browser: **https://rancher.192.168.2.60.sslip.io**. Benutzer **admin**, Passwort = `rancher_admin_password`. Das Zertifikat ist selbstsigniert. Unter *Cluster Management* siehst du `local` (Rancher selbst) und `quickstart-rke2` (3 CP + 2 Worker).

> Ist das Repo privat, funktioniert der `curl`-Download nicht. Dann lade das Archiv auf einem anderen Rechner herunter und kopiere es mit `scp` auf den Host.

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
| Registrierung | `registration.enabled=true` + `registration.regCode`. Rancher registriert sich beim SCC, Status unter *Global Settings → Registration* |
| Container-Images | `systemDefaultRegistry` bzw. RKE2 `system-default-registry` = `registry.rancher.com` |
| RKE2-Binaries | aus `prime_artifacts_url`, falls gesetzt, sonst öffentliche Binaries |

Verlangt dein Prime-Helm-Repo bzw. verlangen die Prime-Artifacts einen Login (die URLs stehen in der Prime-only-Doku im SCC):

```hcl
rancher_prime_chart_repo    = "https://..."
rancher_prime_repo_username = "scc-user"
rancher_prime_repo_password = "scc-passwort"
prime_artifacts_url         = "https://..."
```

Ohne Key (`rancher_prime_registration_code = ""`) wird Prime trotzdem installiert. Die Registrierung holst du dann in der UI nach.
**Community statt Prime:** `rancher_edition = "community"`.

> `terraform.tfvars` ist in `.gitignore`. Hinweis: Passwort, Key und Join-Token stehen auch in den cloud-init-ISOs im Storage-Pool und in `/etc/rqs/env` (Modus 0600) in den VMs. Für ein Lab ist das in Ordnung, für Produktion nicht.

## Befehle (`qs.sh`)

| Befehl | Zweck |
|---|---|
| `./qs.sh check` | KVM-Host prüfen: libvirt-Socket, Pool, Netz, SSH-Key, tfvars |
| `./qs.sh up` | VMs anlegen (`terraform init` + `apply`) |
| `./qs.sh status` | Bootstrap-Fortschritt aller VMs (letzte Logzeile oder FERTIG) |
| `./qs.sh diag [IP]` | Diagnose aller VMs oder einer IP: Bootstrap, Dienste, API-Ports, Ingress (HTTPS-Test), Log, Pods, Helm |
| `./qs.sh url` | prüft die Rancher-URL alle 10 s, bis sie online ist |
| `./qs.sh url --watch` | beobachtet die Rancher-URL dauerhaft (`INTERVAL=5 ./qs.sh url --watch`) |
| `./qs.sh cni-cleanup [IP\|all]` | Reparatur bei „no IP addresses available“: installiert `iptables` nach, gibt verwaiste Pod-IPs frei und startet Traefik und hängende Pods neu. Standard: Rancher-Node, `all` = alle VMs |
| `./qs.sh rancher-upgrade [VERSION\|latest]` | Rancher aktualisieren. Ohne Version: installierte und verfügbare Versionen anzeigen |
| `./qs.sh autostart` | VMs mit dem KVM-Host starten und beim Herunterfahren sauber stoppen (auf dem Host, als root) |
| `./qs.sh dns-fix` | trägt `rancher.<IP>.sslip.io` fest in CoreDNS ein (beide Cluster) und startet den `cattle-cluster-agent` neu. Für bestehende VMs, neue machen das automatisch |
| `./qs.sh import` | Import des Downstream-Clusters in Rancher erneut ausführen und den Status des `cattle-cluster-agent` zeigen |
| `./qs.sh kubectl-access` | richtet kubectl für den Benutzer `rancher` auf bereits laufenden VMs ein |
| `./qs.sh kubeconfig` | holt `kubeconfig-downstream.yaml` und `kubeconfig-rancher.yaml` ins Repo-Verzeichnis |
| `./qs.sh output` | Rancher-URL, IPs |
| `./qs.sh down` | alles löschen (`terraform destroy`), siehe *Umgebung zurücksetzen* |
| `./qs.sh tf <args>` | beliebiger Terraform-Befehl |

`qs.sh` sucht der Reihe nach `terraform`, `tofu` und `podman`. Mit `TF_BIN=/pfad/terraform` erzwingst du ein bestimmtes Binary, mit `TF_IMAGE=docker.io/hashicorp/terraform:1.13` ein bestimmtes Container-Image.

## Zugriff auf die Cluster (kubectl als Benutzer `rancher`)

Auf dem **Rancher-Node** (.60) und den **Control-Plane-Nodes** (.61–.63) ist `kubectl` für den Benutzer `rancher` eingerichtet (`~/.kube/config`), ebenso für root. Den Benutzer bestimmt `ssh_user`.

```bash
ssh rancher@192.168.2.61
kubectl get nodes -o wide                # Downstream-Cluster (3 CP + 2 Worker)

ssh rancher@192.168.2.60
kubectl -n cattle-system get pods,ingress   # Rancher (local-Cluster)
helm list -A
```

Auf den **Workern** gibt es kein Admin-Kubeconfig. Für Diagnosen dort nutzt du einen Control-Plane-Node.

Wurden deine VMs mit einer älteren Version gebaut, richtest du kubectl ohne Neuaufbau nach:

```bash
./qs.sh kubectl-access
```

Kubeconfigs auf den KVM-Host holen: `./qs.sh kubeconfig`. Das legt `kubeconfig-downstream.yaml` und `kubeconfig-rancher.yaml` an.

## Diagnose und URL-Test

### Ist Rancher online?

```bash
./qs.sh url               # prüft alle 10 s und endet, sobald Rancher antwortet
./qs.sh url --watch       # beobachtet dauerhaft (Strg+C zum Beenden)
INTERVAL=5 ./qs.sh url --watch
```

Beispielausgabe:

```
16:58:10  OFFLINE  Port 443 zu | /ping = keine Antwort | HTTP 000
16:58:20  OFFLINE  Port 443 offen | /ping = keine Antwort | HTTP 404
16:58:30  ONLINE   Port 443 offen | /ping = pong | HTTP 200
```

- **Port 443 zu:** RKE2 bzw. der Ingress-Controller auf dem Rancher-Node läuft noch nicht. Der Bootstrap ist noch nicht so weit oder hängt (siehe `diag`).
- **Port offen, HTTP 404:** Der Ingress-Controller läuft, aber Rancher ist noch nicht installiert oder noch nicht bereit.
- **ONLINE:** Die UI ist erreichbar.

Ohne `qs.sh` geht es von jedem Rechner im LAN auch mit `watch` und `curl`:

```bash
watch -n 5 "curl -sk -o /dev/null -w '%{http_code}\n' https://rancher.192.168.2.60.sslip.io/ping"
```

`--resolve` macht den Test unabhängig vom DNS:

```bash
curl -sk --resolve rancher.192.168.2.60.sslip.io:443:192.168.2.60 https://rancher.192.168.2.60.sslip.io/ping   # erwartet: pong
```

### Was läuft auf den VMs?

```bash
./qs.sh diag                 # alle VMs
./qs.sh diag 192.168.2.60    # nur der Rancher-Node
```

Pro VM zeigt `diag`:

- ob der Bootstrap fertig ist
- den Zustand von `rke2-server` und `rke2-agent`
- die lauschenden Ports 6443 (API) und 9345 (RKE2-Supervisor)
- den Ingress auf 80/443: NAT-Regel vorhanden? Was antwortet `https://<IP>/`?
- die letzten 15 Logzeilen
- Nodes, Pods, die nicht laufen, den Ingress-Controller, die Rancher-Pods und den Ingress sowie die Helm-Releases

> **Port 443 fehlt in `ss -lntp`, das ist normal:** Der RKE2-Ingress-Controller (ingress-nginx oder Traefik) nutzt einen Kubernetes-**hostPort**. Ports 80/443 werden per iptables-NAT in den Ingress-Pod weitergeleitet und lauschen dort im Netz-Namespace des Pods. Darum taucht 443 auf dem Node nie in `ss` oder `netstat` auf. Teste stattdessen mit `curl -sk https://192.168.2.60/` oder `./qs.sh url`.

### Wichtig: macvtap und der KVM-Host

Nutzt dein libvirt-Netz `default` **macvtap**, kann der KVM-Host selbst die VMs **nicht** erreichen. Das ist eine Eigenschaft von macvtap, kein Fehler im Quickstart. Erkennbar ist es an `<forward mode='bridge'>` zusammen mit `<interface dev='...'/>` in `virsh net-dumpxml default`. `./qs.sh check` weist darauf hin.

Dann gilt:

- `ssh`, `./qs.sh status/diag/url` und der Browser funktionieren **vom KVM-Host aus nicht**, von jedem anderen Rechner im LAN schon.
- Abhilfe: `qs.sh` von einem anderen LAN-Rechner aus nutzen (das Repo dort klonen und `terraform.tfstate` mitkopieren), oder auf dem Host eine Linux-Bridge `br0` einrichten und in `terraform.tfvars` `libvirt_network_name = ""` mit `bridge_name = "br0"` setzen.

Mit einer Linux-Bridge (`<bridge name='br0'/>` im Netz `default`) erreicht auch der Host die VMs.

## Rancher aktualisieren

```bash
./qs.sh rancher-upgrade            # installierte und verfügbare Versionen anzeigen
./qs.sh rancher-upgrade 2.15.5     # auf eine bestimmte Version
./qs.sh rancher-upgrade latest     # auf die neueste Version im Repo
```

Ablauf auf dem Rancher-Node:

1. `helm repo update`, dann installierte Version, Kubernetes-Version und die 10 neuesten Chart-Versionen anzeigen.
2. Upgrade-Pfad prüfen: kein Downgrade und **keine Minor-Version überspringen** (z. B. 2.13 → 2.15 nur über 2.14). Mit `FORCE=1` lässt sich das übergehen, was nicht empfohlen ist.
3. Die Kubernetes-Versionen anzeigen, die das neue Chart erlaubt.
4. Sicherung von Helm-Werten und Rancher-Settings nach `/root/rancher-upgrade-backup-<Datum>/`.
5. Prüflauf (`helm upgrade --dry-run`), dann das Upgrade mit denselben Werten (`/root/rancher-values.yaml`: Hostname, Prime-Registrierung, Registry).
6. Warten, bis Rancher läuft, danach automatisch `./qs.sh url`.

Vor dem Upgrade fragt der Befehl nach. `YES=1 ./qs.sh rancher-upgrade latest` fragt nicht. Die `cattle-cluster-agent`s im Downstream-Cluster aktualisiert Rancher danach selbst.

**Vorher:**
- Die [Release Notes](https://github.com/rancher/rancher/releases) und die [Support Matrix](https://www.suse.com/suse-rancher/support-matrix/) lesen.
- Prüfen, ob die neue Version deine Kubernetes-Version (RKE2) unterstützt. Andernfalls bricht schon der Prüflauf ab, und es ändert sich nichts.
- Für Produktion vorher ein Backup mit dem *Rancher Backup Operator* machen.

Damit neue Builds dieselbe Version bekommen, setz anschließend `rancher_version` in `terraform/terraform.tfvars`.

## VMs mit dem KVM-Host starten

Terraform setzt für alle VMs `autostart`. Auf **SL Micro** laufen die libvirt-Dienste aber nur per Socket-Aktivierung. Dann startet beim Booten niemand die VMs. Einmalig auf dem KVM-Host als root:

```bash
./qs.sh autostart
```

Das macht:

- **libvirt-Dienste beim Booten starten:** `virtqemud`, `virtnetworkd`, `virtstoraged` und `virtproxyd` als Dienst aktivieren, bzw. `libvirtd` auf SLE Micro 5.x.
- **Netz und Pool automatisch starten:** Netz `default` und Pool `images` mit `net-autostart` und `pool-autostart`.
- **VMs automatisch starten:** `virsh autostart` für alle `rqs-`-VMs.
- **Sauber herunterfahren:** `libvirt-guests` so einstellen, dass die VMs beim Herunterfahren des Hosts **ordentlich heruntergefahren** werden (`ON_SHUTDOWN=shutdown`, bis zu 300 s) und nicht hart gestoppt. Das schützt etcd. `ON_BOOT=ignore`, denn das Starten übernimmt autostart.
- **Status:** am Ende `virsh list --all --autostart`.

Nach einem Neustart des Hosts sind die VMs nach wenigen Minuten wieder da. RKE2 startet von selbst, Rancher ist nach ca. 3–5 Minuten erreichbar (`./qs.sh url`). Testen kannst du das mit einem Reboot des Hosts und danach `virsh list --all`.

## Umgebung zurücksetzen (Reset)

> **Hinweis zu Updates:** Ändert sich nach einem `git pull` etwas an `bootstrap.sh` oder an cloud-init, will `./qs.sh up` die VMs **neu bauen**. Kleinere Nachrüstungen auf laufenden VMs gehen ohne Neuaufbau, z. B. `./qs.sh kubectl-access`. Prüf vorher mit `./qs.sh plan`, was passieren würde.

Damit löschst du alle Quickstart-VMs und startest mit der aktuellen Version im Repo neu. Alle Befehle laufen als root im Repo-Verzeichnis auf dem KVM-Host.

> **Achtung:** Dabei werden alle VMs mit dem Präfix `rqs-`, ihre Disks und damit auch alle Daten in Rancher und im Downstream-Cluster endgültig gelöscht. Andere VMs auf dem Host bleiben unberührt.

### 1. Prüfen, was Terraform kennt

```bash
terraform -chdir=terraform state list
```

Hier stehen z. B. `libvirt_domain.vm["rqs-rancher"]` und `libvirt_volume.disk[...]`. Ist die Liste leer, weiter mit Schritt 3.

### 2. Alles mit Terraform löschen

Mach das **vor** einem `git pull`, solange Code und State zusammenpassen:

```bash
./qs.sh down        # oder: terraform -chdir=terraform destroy
```

Prüf die Liste (VMs, Disks, cloud-init-ISOs, Basis-Image) und bestätige mit `yes`.

### 3. Kontrollieren, dass nichts übrig ist

```bash
virsh list --all | grep rqs-
virsh vol-list images | grep rqs-
```

Beide Befehle dürfen nichts mehr ausgeben. Steht noch etwas da, folgt Schritt 4, sonst weiter mit Schritt 5.

### 4. Nur falls nötig: Reste direkt in libvirt löschen

Das brauchst du, wenn `destroy` fehlschlägt oder der State schon gelöscht ist:

```bash
for vm in $(virsh list --all --name | grep '^rqs-'); do
  virsh destroy "$vm" 2>/dev/null; virsh undefine "$vm"
done
for vol in $(virsh vol-list images | awk '/rqs-/{print $1}'); do
  virsh vol-delete --pool images "$vol"
done
```

Bei einem anderen Storage-Pool ersetzt du `images` durch dessen Namen. Hast du früher `network_mode = "nat"` genutzt, entfernst du auch das NAT-Netz:

```bash
virsh net-destroy rqs-net; virsh net-undefine rqs-net
```

### 5. Terraform-Zustand und lokale Dateien zurücksetzen

```bash
cp terraform/terraform.tfvars /root/terraform.tfvars.backup     # Einstellungen sichern
rm -rf terraform/.terraform terraform/.terraform.lock.hcl
rm -f  terraform/terraform.tfstate terraform/terraform.tfstate.backup
rm -rf ansible kubeconfig-*.yaml                                # Reste älterer Versionen
```

### 6. Neueste Version holen

Mit `git`:

```bash
git reset --hard    # verwirft lokale Änderungen an eingecheckten Dateien
git pull
```

Ohne `git` (Download per `curl`) lädst du das Archiv neu und kopierst deine Einstellungen zurück:

```bash
cd /root && rm -rf rancher-quickstart-2026-main
curl -L https://github.com/gabrielstein/rancher-quickstart-2026/archive/refs/heads/main.tar.gz | tar xz
cp /root/terraform.tfvars.backup rancher-quickstart-2026-main/terraform/terraform.tfvars
cd rancher-quickstart-2026-main
```

### 7. `terraform.tfvars` prüfen

`terraform.tfvars` wird von Git ignoriert und bleibt erhalten. Vergleich sie mit `terraform/terraform.tfvars.example`:

- Variablen, die es nicht mehr gibt (z. B. `ssh_private_key_path`, `run_ansible`), löschst du. Sonst meldet Terraform „undeclared variable“.
- `storage_pool` muss zu deinem Pool passen (Standard `images`).

### 8. Neu starten

```bash
./qs.sh check
./qs.sh up
./qs.sh status
```

## KVM-Host mit SL Micro 6.x / SLE Micro 5.x

### libvirt-Socket (`virtproxyd`)

SL Micro 6.x betreibt libvirt als modulare Dienste (`virtqemud`, `virtnetworkd`, `virtstoraged`, …) mit eigenen Sockets wie `/var/run/libvirt/virtqemud-sock`. Den klassischen Socket `/var/run/libvirt/libvirt-sock`, den der Terraform-Provider braucht, stellt erst **`virtproxyd`** bereit. Fehlt er, kommt:

```
failed to connect: dial unix /var/run/libvirt/libvirt-sock: connect: no such file or directory
```

Lösung (als root):

```bash
systemctl enable --now virtproxyd.socket virtproxyd-ro.socket virtproxyd-admin.socket
systemctl enable --now virtqemud.socket virtnetworkd.socket virtstoraged.socket
ls -l /var/run/libvirt/libvirt-sock
```

Fehlt die Unit `virtproxyd`, nachinstallieren (transaktional, danach Neustart):

```bash
transactional-update pkg install libvirt-daemon-proxy
reboot
```

Auf **SLE Micro 5.x** läuft oft noch der klassische `libvirtd`. Dort reicht `systemctl enable --now libvirtd.socket`.

Der lockd-Plugin unter `/usr/lib64/libvirt/lock-driver/` regelt nur Sperren auf VM-Disks und braucht keine Änderung.

### Storage-Pool und Netz prüfen

```bash
virsh pool-list --all        # "images" muss aktiv sein
virsh net-list --all         # "default" muss aktiv sein
virsh net-dumpxml default    # erwartet <forward mode='bridge'/>
```

Pool `images` fehlt:

```bash
mkdir -p /var/lib/libvirt/images
virsh pool-define-as images dir --target /var/lib/libvirt/images
virsh pool-build images && virsh pool-start images && virsh pool-autostart images
```

### Podman und SELinux

`qs.sh` startet Terraform mit `--network host`, bindet `/var/run/libvirt` und `~/.ssh` ein und deaktiviert das SELinux-Labeling nur für diesen Container (`--security-opt label=disable`). Am Host selbst ändert sich dadurch nichts.

### Von einem anderen Rechner aus

Läuft Terraform nicht auf dem Host, sondern z. B. auf deinem Laptop, setzt du in `terraform.tfvars`:

```hcl
libvirt_uri = "qemu+ssh://root@<MICRO-IP>/system?keyfile=/home/<user>/.ssh/id_ed25519&sshauth=privkey"
```

Vorher einmal `ssh root@<MICRO-IP>` ausführen, damit der Host-Key bekannt ist.

## Netzwerk

Die VMs hängen am vorhandenen libvirt-Netz **`default`** im Bridge-Modus. Die festen IPs setzt cloud-init.

| Variable | Standard | Beschreibung |
|---|---|---|
| `network_mode` | `bridge` | `bridge` (LAN) oder `nat` (eigenes libvirt-NAT-Netz) |
| `libvirt_network_name` | `default` | vorhandenes libvirt-Netz im Bridge-Modus |
| `bridge_name` | `br0` | Host-Bridge, nur wenn `libvirt_network_name = ""` |
| `network_cidr` | `192.168.2.0/24` | Netz der VMs |
| `network_gateway` / `dns_servers` | `192.168.2.1` | Gateway und DNS der VMs |
| `ip_range_start` / `ip_range_end` | `60` / `70` | Rancher = Start, dann Control Plane, dann Worker |

## Weitere Variablen

| Variable | Standard | Beschreibung |
|---|---|---|
| `libvirt_uri` | `qemu:///system` | KVM-Host |
| `storage_pool` | `images` | libvirt-Pool für Disks |
| `image_url` | openSUSE Leap 16.0 Minimal-VM Cloud | qcow2 mit cloud-init |
| `controlplane_count` / `worker_count` | `3` / `2` | Downstream-Topologie |
| `vm_memory_mb` / `vm_disk_gb` / `vm_vcpu` | `8192` / `20` / `4` | Größe jeder VM |
| `ssh_user` / `ssh_public_key_path` | `rancher` / `~/.ssh/id_ed25519.pub` | Login in die VMs |
| `rke2_channel` / `rke2_version` | `v1.36` / leer | RKE2-Version, muss von Rancher unterstützt sein (nicht `stable`) |
| `rancher_version` / `cert_manager_version` | leer (neueste) | Chart-Versionen pinnen |
| `rancher_hostname` | `rancher.<IP>.sslip.io` | FQDN der UI |
| `rancher_ingress_class` | leer | z. B. `nginx` oder `traefik`, falls nötig |
| `controlplane_taint` | `true` | Workloads nur auf Workern |

## Troubleshooting

- **`dial unix /var/run/libvirt/libvirt-sock: no such file or directory`:** `virtproxyd` aktivieren (siehe oben).
- **`./qs.sh status` zeigt lange „noch nicht per SSH erreichbar“:** In der VM-Konsole (`virsh console rqs-cp-1`) mit `ip a` prüfen, ob die IP gesetzt ist, und ob das Netz `default` wirklich ins LAN bridged.
- **Eine VM hängt im Bootstrap:** `ssh rancher@<IP> sudo tail -n 50 /var/log/rqs-bootstrap.log`. Nach einer Korrektur mit `sudo systemctl restart rqs-bootstrap` neu starten. Das Skript ist wiederholbar, bis `/var/lib/rqs-bootstrap.done` existiert.
- **Rancher-UI nicht erreichbar:** auf dem Rancher-Node `sudo kubectl -n cattle-system get ingress,pods`. Falls Traefik statt ingress-nginx läuft, `rancher_ingress_class` setzen und die Rancher-VM neu anlegen (`./qs.sh tf apply -replace='libvirt_domain.vm["rqs-rancher"]' -replace='libvirt_cloudinit_disk.init["rqs-rancher"]'`).
- **Helm-Fehler „chart requires kubeVersion: < 1.xx“ im Bootstrap-Log, Port 443 antwortet nicht:** RKE2 ist neuer, als die Rancher-Version erlaubt. Der Channel `stable` kann Rancher voraus sein. `rke2_channel` auf eine unterstützte Minor-Version setzen (Standard `v1.36`, siehe [Rancher Support Matrix](https://www.suse.com/suse-rancher/support-matrix/)) und die Umgebung neu aufbauen (siehe *Umgebung zurücksetzen*). Ein Downgrade einer laufenden VM geht nicht.
- **`Permission denied` beim VM-Start (Host mit AppArmor):** in `/etc/libvirt/qemu.conf` `security_driver = "none"` setzen und libvirt neu starten.
- **Eigener `rancher_hostname`:** Er muss für die VMs per DNS auflösbar sein, weil die Rancher-Agents im Downstream-Cluster ihn benutzen. Mit sslip.io (Standard) klappt das automatisch.
- **`apply` bricht ab, weil Volumes oder VMs `rqs-…` schon existieren:** Es gibt Reste ohne passenden State. Siehe *Umgebung zurücksetzen*, Schritt 4.
- **`failed to allocate for range 0: no IP addresses available in range set: 10.42.x.1-10.42.x.254`:** Der Pod-IP-Pool des Nodes ist mit verwaisten Einträgen voll. Häufigste Ursache: **`iptables` fehlt** auf dem Node (openSUSE Leap 16 Minimal hat es nicht). Das CNI-Plugin `portmap` braucht es für die hostPorts 80/443 des Ingress (Traefik). Jeder fehlgeschlagene Versuch reserviert eine Pod-IP und gibt sie nicht frei, bis der Pool leer ist. Neue VMs installieren `iptables` jetzt automatisch. Für laufende VMs: `./qs.sh cni-cleanup all`. Das installiert `iptables`, gibt die verwaisten IPs unter `/var/lib/cni/networks/k8s-pod-network/` frei und startet Traefik und hängende Pods neu.
- **Downstream-Cluster bleibt in Rancher auf „Pending“:** Den Import macht cp-1 am Ende seines Bootstraps. Es wartet bis zu 1 Stunde auf Rancher, legt den Cluster an und wendet das Registrierungs-Manifest an. Der `cattle-cluster-agent` im Downstream-Cluster verbindet sich dann mit Rancher. „Pending“ heißt: Der Cluster ist angelegt, aber der Agent läuft nicht oder erreicht Rancher nicht.
  1. Downstream-Nodes reparieren, falls dort Pods keine IP bekommen: `./qs.sh cni-cleanup all`
  2. Import erneut ausführen: `./qs.sh import`. Das kopiert das aktuelle `bootstrap.sh` nach cp-1, führt nur den Import aus und zeigt danach Pods und Log des Agents.
  3. Im Agent-Log typische Ursachen: DNS (`rancher.<IP>.sslip.io` nicht auflösbar), CA-Prüfsumme, keine Verbindung zu 192.168.2.60:443. Hast du das `admin`-Passwort in der UI geändert, schlägt der Login fehl. Dann `rancher_admin_password` in `terraform.tfvars` und in `/etc/rqs/env` auf cp-1 anpassen.
- **Agent-Log: `Could not resolve host: rancher.<IP>.sslip.io`, Cluster bleibt „Pending“:** Viele Router blockieren DNS-Antworten mit privaten IPs (DNS-Rebinding-Schutz). Dann können die Pods den Rancher-Hostnamen nicht auflösen. Neue VMs tragen den Namen deshalb fest in CoreDNS ein (`HelmChartConfig` `rke2-coredns` mit `hosts`-Plugin, Datei `/var/lib/rancher/rke2/server/manifests/rqs-coredns.yaml`). Für laufende VMs: `./qs.sh dns-fix`. Prüfen, ob dein Router der Grund ist: `nslookup rancher.192.168.2.60.sslip.io 192.168.2.1` (leer bzw. Fehler) gegen `nslookup rancher.192.168.2.60.sslip.io 1.1.1.1` (liefert 192.168.2.60). Für den Browser brauchst du dann eventuell einen Eintrag in der hosts-Datei deines Rechners oder eine Ausnahme im Router (z. B. bei der FRITZ!Box: DNS-Rebind-Schutz, Ausnahme `sslip.io`).
- **`import` scheitert bei `login`:** Du hast das `admin`-Passwort in der Rancher-UI geändert. Neues Passwort in `terraform/terraform.tfvars` und auf cp-1 in `/etc/rqs/env` (`RANCHER_ADMIN_PASSWORD=...`) eintragen. Läuft der Agent einmal, ist kein erneuter Import nötig.
- **SELinux:** openSUSE Leap 16 nutzt SELinux, die VMs werden für den Quickstart auf `permissive` gesetzt.

## Hinweise

- **Quickstart für Lab und Test:** selbstsignierte Zertifikate, ein Rancher-Node ohne HA, SELinux permissive, Secrets in der cloud-init-ISO.
- Terraform-Provider `dmacvicar/libvirt` ~> 0.8.3 (die 0.9-Reihe hat ein anderes Schema).
