# Raspberry Pi Homelab

![Raspberry Pi 5](https://img.shields.io/badge/Raspberry_Pi_5-C51A4A?style=flat-square&logo=raspberrypi&logoColor=white)
![Docker Compose](https://img.shields.io/badge/Docker_Compose-2496ED?style=flat-square&logo=docker&logoColor=white)
![Ansible](https://img.shields.io/badge/Ansible-EE0000?style=flat-square&logo=ansible&logoColor=white)
![Tailscale](https://img.shields.io/badge/Tailscale-5452FF?style=flat-square&logo=tailscale&logoColor=white)
![Pi-hole](https://img.shields.io/badge/Pi--hole-96060C?style=flat-square&logo=pihole&logoColor=white)
![restic](https://img.shields.io/badge/Offsite_backups-restic-2E7D32?style=flat-square)
![Go agent](https://img.shields.io/badge/Monitoring-Go_agent-00ADD8?style=flat-square&logo=go&logoColor=white)
![Last commit](https://img.shields.io/github/last-commit/m-rola/homelab?style=flat-square)
![License](https://img.shields.io/github/license/m-rola/homelab?style=flat-square)

> A production-style homelab on a single Raspberry Pi 5: network-wide DNS filtering, HTTPS reverse proxy,
> Wi-Fi controller, metrics, and **encrypted offsite backups** — watched by a small Go agent that reports
> to Telegram. No port forwarding: remote access only through Tailscale.

![Uptime Kuma dashboard](screenshots/kuma-dashboard.png)

**Contents:** [Highlights](#highlights) · [Stack](#stack) · [Architecture](#architecture) ·
[Monitoring](#monitoring--alerting) · [Backups](#backups) · [Lessons learned](#lessons-learned) ·
[Quick start](#quick-start) · [Configuration](#configuration) · [Scripts](#scripts) ·
[Restore & DR](#restore--disaster-recovery) · [Security](#security-notes)

---

## Highlights

- **9 Docker Compose services (10 containers)**, one directory each, pinned versions in [`versions.env`](versions.env), health checks and resource limits everywhere
- **Pi-hole + Unbound** — recursive DNS with ad-blocking for the LAN and, through Tailscale, for the phone on mobile data
- **Self-monitoring with a Go agent** — [homelab-agent](https://github.com/m-rola/homelab-agent) checks containers, DNS, backup freshness (local *and* offsite), VPN and the host every minute; one Telegram alert per problem, a recovery message, a daily report; its own heartbeat goes to Uptime Kuma
- **3-2-1-style backups** — nightly consistent local backup (SQLite paused, Pi-hole exported via Teleporter, ~20 MB) and an encrypted, deduplicated **offsite copy over SFTP** with [Backrest](https://github.com/garethgeorge/backrest)/restic
- **Hands-off updates with rollback** — every night the agent picks newer patch/minor image versions from Docker Hub (at least 3 days old; majors only reported), then the Pi backs up, updates, checks health and **rolls back** a broken container; OS, Raspberry Pi and Docker packages via `unattended-upgrades` with a reboot at 04:30 only when needed
- **Metrics** — [Beszel](https://github.com/henrygd/beszel) for CPU / RAM / disk / temperature / container history
- **Reproducible** — Ansible provisioning, `provision.sh`, one-command restore, written disaster-recovery playbook

---

## Stack

| Service | Role | Port |
|---|---|---|
| [Pi-hole](https://pi-hole.net) | DNS ad-blocking, local DNS records | :53 · UI :8080 |
| [Unbound](https://nlnetlabs.nl/projects/unbound/) | Recursive resolver (no upstream provider) | :5335 |
| [Nginx Proxy Manager](https://nginxproxymanager.com) | Reverse proxy, wildcard Let's Encrypt via DNS-01 | :80 · :443 · UI :8181 |
| [Uptime Kuma](https://github.com/louislam/uptime-kuma) | Availability dashboard, push monitor for the agent | :3001 |
| [NetAlertX](https://github.com/jokob-sk/NetAlertX) | New-device detection on the LAN | :20211 |
| [Tailscale](https://tailscale.com) | Remote access, subnet router for the LAN | host |
| [Omada Controller](https://github.com/mbentley/docker-omada-controller) | TP-Link access point management | :8043 |
| [Backrest](https://github.com/garethgeorge/backrest) | restic with a UI — offsite backups to the VPS | 127.0.0.1:9898 (SSH tunnel) |
| [Beszel](https://github.com/henrygd/beszel) | Metrics hub + agent | :8090 |
| [Vikunja](https://vikunja.io) | Tasks and kanban boards | :3456 |
| [homelab-agent](https://github.com/m-rola/homelab-agent) | Health checks, alerts, daily report (systemd, not a container) | 127.0.0.1:9101 `/status` |
| ~~[CrowdSec](https://crowdsec.net)~~ | Disabled — no inbound internet traffic to analyse; compose kept | — |

**Hardware:** Raspberry Pi 5 · 8 GB RAM · USB SSD (110 GB) · Ethernet

---

## Architecture

```mermaid
flowchart LR
    subgraph LAN[Home LAN]
        Clients[Laptops, phones, IoT]
        APs[TP-Link access points]
    end

    Phone[Phone on mobile data] -->|Tailscale| TS

    subgraph RPi[Raspberry Pi 5]
        TS[Tailscale<br/>subnet router]
        PiHole[Pi-hole :53]
        Unbound[Unbound :5335]
        NPM[Nginx Proxy Manager<br/>HTTPS *.domain]
        Kuma[Uptime Kuma]
        NetAlertX[NetAlertX]
        Omada[Omada Controller]
        Beszel[Beszel]
        Vikunja[Vikunja]
        Backrest[Backrest / restic]
        Agent[homelab-agent<br/>Go · systemd]
        Backup[backup.sh<br/>Sunday 02:00]
    end

    Clients -->|DNS| PiHole --> Unbound --> Root[Root DNS servers]
    TS -->|DNS + LAN routes| PiHole
    Clients -->|HTTPS| NPM --> Kuma & NetAlertX & PiHole
    Omada --- APs

    Backup -->|backups/current| Backrest -->|SFTP, encrypted, daily 03:30| VPS[(VPS<br/>restic repository)]
    Agent -->|checks: Docker API, DNS,<br/>Backrest API, tailscale0| RPi
    Agent -->|alerts, daily report| Telegram[Telegram]
    Agent -->|heartbeat| Kuma
    Update[update.sh 01:00<br/>backup · update · rollback] -->|homelab-agent updates| Hub[(Docker Hub)]
    Update -->|report| Telegram
    Backrest -->|failure| Telegram
```

---

## Monitoring & alerting

Three layers, each answering a different question:

| Layer | Question | Where |
|---|---|---|
| **homelab-agent** | *Is anything broken right now?* — alerts and a daily report | Telegram |
| **Uptime Kuma** | *Was it available over time?* — plus a push monitor that alerts if the agent itself stops | :3001 |
| **Beszel** | *How has the host behaved?* — CPU, RAM, disk, temperature, containers | :8090 |

The agent ([source](https://github.com/m-rola/homelab-agent), config: [`config/homelab-agent.yaml`](config/homelab-agent.yaml))
runs every minute, alerts after 3 failed runs in a row, sends a reminder every 12 h while a problem lasts,
and a recovery message when it is fixed. State is kept on disk, so a reboot neither repeats nor loses alerts.

```text
$ make agent-status
OK  Offsite backup offsite  last backup 2026-11-29 17:58 (1h22m0s ago)
OK  Backup local            last backup 2026-11-29 17:58 (1h22m0s ago)
OK  Disk /                  31% used (72.0 GB free of 109.5 GB)
OK  DNS 127.0.0.1:53        google.com → 142.250.120.139 in 1 ms
OK  DNS 127.0.0.1:5335      google.com → 142.250.109.138 in 2 ms
OK  Containers              11 running, all healthy
OK  Interface tailscale0    up, 3 address(es)
OK  Load                    0.20 0.18 0.18 (4 CPUs)
OK  Reboot                  not needed
OK  CPU temperature         51.8°C
```

Example messages:

```text
🔴 rpi — Offsite backup offsite
last backup 2026-11-22 03:31 (8d…), expected every 194h0m0s

✅ rpi — Offsite backup offsite: OK again (was failing for 2h 5m)
last backup 2026-11-29 05:36 (1m0s ago)
```

| Telegram | |
|---|---|
| ![Watchdog alerts](screenshots/watchdog_telegram.png) | ![Backup alert](screenshots/telegram-backup-alert.png) |
| ![Service down alert](screenshots/telegram-service-down-alert.png) | ![Daily report (previous script version)](screenshots/telegram-report.png) |

*Screenshots show the earlier shell-script alerts; the agent's messages have the format above.*

---

## Updates

| What | How | When |
|---|---|---|
| **Container images** (Pi-hole, NPM, Kuma, …) | `homelab-agent updates` checks Docker Hub for every image in [`versions.env`](versions.env): the newest patch/minor (≥ 3 days old) goes to `versions.auto.env` (overrides `versions.env`); majors are reported once | 01:00 |
| ↳ on the Pi | `update.sh`: `git fetch` (new commits are only *reported* — you pull them yourself) → `homelab-agent updates` → only services whose image changed → **backup** → pull & restart one by one → **wait until healthy** → if not, **roll back** to the previous version and pin it in `versions.local.env` → Telegram report | 01:00 |
| **OS packages** (Debian, Raspberry Pi kernel/firmware, Docker Engine) | `unattended-upgrades` ([config](config/apt/52homelab-unattended-upgrades)) | ~06:00 |
| **Reboot** | only when an update requires it | 04:30 |
| **homelab-agent** | bump `HOMELAB_AGENT_VERSION`, then `make install-agent` (needs sudo); the nightly report says when a newer one is wanted | manual |

```text
🔄 rpi — nightly update
✅ pihole 2026.10.1 → 2026.11.0
↩️ uptime-kuma 2.6.0 failed the health check — rolled back to 2.5.9 (pinned in versions.local.env)
```

---

## Backups

| | Local | Offsite |
|---|---|---|
| **When** | weekly, Sunday 02:00 (`scripts/backup.sh`, cron) — and before every container update | daily, 03:30 (Backrest plan `homelab`) |
| **Where** | `backups/<date>/`, newest also in `backups/current/` | restic repository on a VPS, over SFTP (chrooted, SFTP-only account) |
| **Retention** | 30 days (~4 backups) | 7 daily · 8 weekly · 6 monthly (+ 30 days of daily root-only copies on the VPS) |
| **Format** | one `.tar.gz` per service (`gzip --rsyncable`) + `checksums.sha256` | encrypted, deduplicated snapshots |
| **Watched by** | homelab-agent (`backup:local`, max age 8 days) | homelab-agent via the Backrest API (`backrest:offsite`) + Backrest's Telegram hook on failure |

**Consistency over size.** Uptime Kuma, NetAlertX, Vikunja and the Beszel hub (SQLite) are *paused* for the few seconds
their archive takes. Pi-hole is exported with its built-in **Teleporter** (settings, lists, groups, local DNS);
`gravity.db` (rebuilt from the lists), the query log and downloaded blocklists are skipped, as are Omada's device
firmware and MongoDB diagnostics. Result: **~20 MB per backup instead of ~880 MB**, and every byte is something
that cannot be downloaded again.

```text
backups/current/
├── pihole-teleporter.zip   Pi-hole settings, lists, groups, local DNS
├── pihole.tar.gz           pihole.toml and friends (no databases)
├── nginx.tar.gz            NPM hosts, users (logs excluded)
├── nginx-letsencrypt.tar.gz
├── uptime-kuma.tar.gz      monitors + history (SQLite, consistent)
├── netalertx.tar.gz
├── omada.tar.gz            controller database (enable Omada's Auto Backup as well)
├── beszel.tar.gz · vikunja.tar.gz · backrest-config.tar.gz · tailscale.tar.gz · crowdsec-config.tar.gz
├── env                     copy of .env (mode 600; encrypted offsite)
├── crontab                 the user's scheduled jobs (mode 600)
└── checksums.sha256
```

> The restic password (`BACKREST_RESTIC_PASSWORD` in `.env`) must also live outside the Pi — a password manager.
> Without it the offsite copy cannot be read.

---

## Lessons learned

Real incidents from this setup, and what changed because of them:

| Incident | Root cause | Fix |
|---|---|---|
| **No backups for 18 days, nobody noticed** | `grep` without a match under `set -o pipefail` silently ended `install-cron.sh`; cron was never installed — and the monitoring was installed by the same script | `\|\| true` on optional lookups; monitoring moved to a separate always-on service (homelab-agent) with an external heartbeat, so *nothing running* is itself an alert |
| **Tailscale container restarted 56,000 times** | expired auth key; the container retried login on every start | `TS_AUTH_ONCE=true` (log in only without saved state); the agent checks `tailscale0` |
| **Slow browsing on mobile through Tailscale** | the tailnet DNS server pointed at the IP of the deleted old node | DNS set to the new node; node IP worth pinning in the admin panel |
| **SSH from the Pi to the VPS hung after connect** | the home router drops packets with a DSCP mark (OpenSSH sets one by default) | `IPQoS none` in the SSH config used by Backrest |
| **Clock never synchronised** | same router: `systemd-timesyncd` marks NTP packets with DSCP EF and gets no reply; the Pi 5 has no RTC battery | chrony (no DSCP marking), NTP servers by IP |
| **Nightly `git pull` was a takeover path** (security review) | the Pi ran whatever reached `master` with Docker (root-equivalent) rights, so a compromised GitHub account meant root at home within a day | the Pi only `git fetch`es and reports new commits; pulling is a manual, reviewed step |
| **Alert spam** | a stateless watchdog repeated the same Telegram message every 5 minutes | alert state with *fail after N*, reminders and recovery messages |

---

# Technical documentation

## Prerequisites

- Raspberry Pi 5 (8 GB recommended — Omada alone needs ~1.5 GB) or any arm64/amd64 Debian/Ubuntu box
- Raspberry Pi OS Lite (64-bit) or Debian/Ubuntu Server, an SSD rather than an SD card
- Domain on Cloudflare DNS (wildcard Let's Encrypt via DNS-01), Telegram bot, Tailscale account (free tier)
- For offsite backups: any SSH/SFTP host (a small VPS)

## Quick start

```bash
# 1. OS + Docker
git clone git@github.com:YOUR_USER/homelab.git ~/homelab && cd ~/homelab
sudo ./provision.sh                     # or: make ansible-provision (from a laptop)

# 2. Secrets and local DNS
cp .env.example .env && nano .env
cp config/pihole-custom-dns.list.example config/pihole-custom-dns.list && nano config/pihole-custom-dns.list
find docs/ -name "*.md" -exec sed -i 's/example\.com/yourdomain.com/g' {} +

# 3. Services
make start && make status

# 4. Monitoring agent (systemd) + cron (backups, updates)
make install-agent
make install
```

Then in the web UIs: Backrest (`ssh -L 9898:127.0.0.1:9898 pirpi`, then http://localhost:9898) — add the SFTP repository and the `homelab` plan
(SSH config template: [`config/backrest/ssh_config.example`](config/backrest/ssh_config.example));
Beszel (:8090) — add the local system and put its key into `BESZEL_AGENT_KEY`;
Uptime Kuma — a *Push* monitor whose URL goes into `heartbeat.url` of `/etc/homelab-agent/config.yaml`.

## Configuration

All secrets live in a single gitignored `.env`; each container receives only its own variables.
Full annotated template: [`.env.example`](.env.example).

| Variable | Used by |
|---|---|
| `PIHOLE_PASSWORD` | Pi-hole web UI / API |
| `TS_AUTHKEY` | Tailscale first login (not needed afterwards — `TS_AUTH_ONCE`) |
| `TELEGRAM_BOT_TOKEN`, `TELEGRAM_CHAT_ID` | scripts, homelab-agent, Backrest |
| `CF_API_TOKEN` | NPM DNS-01 challenge (scoped: Zone → DNS → Edit) |
| `BESZEL_AGENT_KEY` | Beszel agent (hub's public key) |
| `VIKUNJA_SECRET`, `VIKUNJA_PUBLIC_URL`, `VIKUNJA_UID`, `VIKUNJA_LANGUAGE` | Vikunja sessions, address in the browser, owner of its data, language of new accounts |
| `BACKREST_RESTIC_PASSWORD` | offsite restic repository — **keep a copy outside the Pi** |
| `BACKUP_CRON`, `BACKUP_RETENTION_DAYS`, `BACKUP_ROOT` | `backup.sh` schedule, local retention, location |

Image versions: [`versions.env`](versions.env) (including `HOMELAB_AGENT_VERSION`).

## Scripts

Most scripts are exposed as `make` targets — `make help` lists them.

| `make` target | Script | What it does |
|---|---|---|
| `make start` / `stop` / `status` | `start-all.sh`, `stop-all.sh` | all services from `scripts/services.sh` |
| `make update` | `update.sh` | backup → pull → restart, per service; aborts if the backup fails |
| `make backup` | `backup.sh` | consistent local backup now |
| — | `restore.sh` | restore a backup (archives, Pi-hole Teleporter import, gravity rebuild) |
| `make install-sudo` | `install-sudo.sh` | backup tar helper + its single passwordless sudo rule |
| `make install-agent` | `install-agent.sh` | install / upgrade homelab-agent (release download + checksum, systemd) |
| `make agent-status` | — | run all agent checks now |
| `make check-updates` | — | show newer image versions (dry run) |
| `make versions` | — | versions the Pi runs beyond `versions.env` (copy them to git) |
| `make install` | `install-cron.sh` | cron jobs (backup, update) + logrotate |
| `make firewall` | `setup-firewall.sh` | Docker-aware UFW rules (currently disabled by choice, see [network](docs/network.md)) |
| `make report` | — | send the agent's daily report now |

## Restore & disaster recovery

```bash
# local backup
scripts/restore.sh                 # pick backups/<date>; verifies checksums first

# offsite: restore the latest "homelab" snapshot in Backrest (:9898) into backups/<name>/, then:
scripts/restore.sh
```

Full playbook: [docs/disaster-recovery.md](docs/disaster-recovery.md). In short — install the OS, `provision.sh`,
restore `.env`, restore data, `make install-agent && make install`, verify with `make agent-status`.

| Scenario | Estimated time |
|---|---|
| Restore data from the local backup | 5–10 min |
| New disk / new Pi, restore from the VPS | ~1 hour |

## Security notes

- **No port forwarding** — nothing on the Pi is reachable from the internet; remote access only through Tailscale
- **TLS everywhere on the LAN** — NPM with wildcard Let's Encrypt certificates (Cloudflare DNS-01, scoped token)
- **Offsite account is minimal** — chrooted, SFTP-only user on the VPS with a key restricted to that use; data encrypted by restic before it leaves the Pi
- **Least privilege** — one `.env`, gitignored; every container gets only its variables; `no-new-privileges` and resource limits on every service; the agent runs as a hardened systemd unit (read-only system)
- **Firewall** — UFW is off by choice (no inbound traffic); `setup-firewall.sh` is the supported way to enable it with Docker
- **Admin UIs are not open to the LAN by default** — Backrest (holds the restic password, can delete backups) and the agent's `/status` listen on `127.0.0.1` only (SSH tunnel); NetAlertX requires a password; VNC and rpcbind are off (the LAN has IoT devices)
- **Offsite history the Pi cannot delete** — the VPS keeps daily root-only copies of the restic repository outside the SFTP chroot (30 days)
- **Nothing from GitHub runs unreviewed** — the nightly job only `git fetch`es; you pull. The only passwordless sudo is a root-owned tar helper restricted to `data/` (plain `tar` can execute commands)
- **CrowdSec** — disabled for the same reason; compose and config kept for when a port is ever exposed

## Project structure

```text
compose/<service>/   one docker-compose.yml per service
config/              versioned config: Docker daemon, Pi-hole DNS template, agent, Backrest SSH template
ansible/             provisioning playbooks and roles (secrets in an encrypted vault)
docs/                architecture, network, services, disaster recovery, troubleshooting
scripts/             automation: backup, restore, update, agent install, cron, firewall
screenshots/         dashboards and alerts (real IPs and hostnames blurred)
versions.env         pinned image versions
data/, backups/      runtime data and local backups — not in git
```

## License

MIT
