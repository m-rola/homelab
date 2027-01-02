# Architecture

One Raspberry Pi 5 (`192.168.0.101`) runs every service in Docker Compose, plus the
[homelab-agent](https://github.com/m-rola/homelab-agent) as a systemd service.
Nothing is port-forwarded on the router; remote access goes through Tailscale.

```mermaid
flowchart TD
    Clients[LAN / Wi-Fi clients]
    APs[TP-Link access points]
    Phone[Phone / laptop away from home]

    subgraph RPi[Raspberry Pi 5 · 192.168.0.101]
        TS[Tailscale<br/>subnet router 192.168.0.0/24, 192.168.1.0/24]
        PiHole[Pi-hole<br/>DNS :53 · UI :8080]
        Unbound[Unbound<br/>:5335]
        NPM[Nginx Proxy Manager<br/>:80 · :443 · UI :8181]
        Kuma[Uptime Kuma :3001]
        NetAlertX[NetAlertX :20211]
        Omada[Omada Controller :8043]
        Beszel[Beszel hub :8090 + agent]
        Vikunja[Vikunja :3456]
        Backrest[Backrest :9898]
        Agent[homelab-agent<br/>systemd · /status :9101]
        BackupSh[backup.sh · Sunday 02:00]
    end

    VPS[(VPS<br/>restic repository<br/>SFTP-only account)]
    Telegram[Telegram]
    Root[Root / TLD DNS servers]

    Clients -->|DNS| PiHole -->|upstream| Unbound -->|recursive| Root
    Clients -->|HTTPS *.example.com| NPM
    NPM --> Kuma & NetAlertX & PiHole
    Phone -->|WireGuard| TS -->|LAN routes, DNS| PiHole
    Omada --- APs

    BackupSh -->|backups/current| Backrest -->|encrypted, daily 03:30| VPS
    Agent -->|Docker API, DNS, Backrest API,<br/>tailscale0, disk, temperature| RPi
    Agent -->|alerts, daily report 09:00| Telegram
    Agent -->|heartbeat every minute| Kuma
    Backrest -->|failure| Telegram
    Update[update.sh 01:00] -->|homelab-agent updates| Hub[(Docker Hub)]
    Update -->|report| Telegram
```

## Flows

### DNS

```text
LAN client ──► Pi-hole :53 ──► Unbound :5335 ──► root / TLD / authoritative servers
                  │
                  └─ local records (config/pihole-custom-dns.list) answer *.example.com with 192.168.0.101
```

Through Tailscale the same path is used: the tailnet's DNS server is the Pi's Tailscale address,
so ad-blocking also works on mobile data. Only DNS goes home — web traffic leaves from the phone.

### HTTPS on the LAN

```text
client ──► https://status.example.com ──► NPM :443 (wildcard Let's Encrypt, DNS-01) ──► service
```

### Remote access

```text
phone (mobile data) ──► Tailscale ──► rpi-tailscale (subnet router) ──► 192.168.0.x
```

### Backups

```text
Sun 02:00  backup.sh (also before every container update)   data/ ──► backups/<date>/*.tar.gz  (+ hard links in backups/current/)
03:30      Backrest    backups/current ──► restic (encrypted, deduplicated) ──► VPS over SFTP
                   retention 7 daily · 8 weekly · 6 monthly; Telegram on failure
```

### Monitoring

```text
every minute   homelab-agent runs 10 checks ──► alert after 3 failures · reminder 12 h · recovery
               └─ heartbeat ──► Uptime Kuma push monitor (alerts if the agent stops)
09:00          homelab-agent daily report ──► Telegram
01:00          update.sh: git fetch (report new commits, never auto-pull) → homelab-agent updates (Docker Hub) → backup → update → health check → rollback → report
04:30          reboot, only if an OS update requires it (unattended-upgrades)
continuous     Beszel agent ──► Beszel hub (history and graphs)
```

## Docker networks

- `homelab` (external bridge) — most services; created by `restore.sh` / `provision.sh`
- `host` — Tailscale (subnet routing), Omada (device discovery), Beszel agent (host metrics)

## Why it looks like this

- **No port forwarding** — the attack surface from the internet is zero; CrowdSec and UFW are therefore off
  (kept in the repo for the day a port is exposed).
- **Agent outside Docker** — it must keep working when Docker does not, and it reads host data
  (`/sys`, `/proc`, interfaces) without extra privileges.
- **Backups split in two steps** — `backup.sh` knows how to make each service consistent;
  Backrest/restic only ships finished files, encrypted, with deduplication and retention.
