# Network

## Host

- Raspberry Pi 5, LAN IP `192.168.0.101` (DHCP reservation on the router)
- Homelab path: `~/homelab`
- Router: **no port forwarding**, no public IPv6 exposure — nothing on the Pi is reachable from the internet

## Ports

| Service | Address | Notes |
|---|---|---|
| Pi-hole | `192.168.0.101:53`, `:8080` | DNS + web admin |
| Unbound | `192.168.0.101:5335` | upstream for Pi-hole |
| Nginx Proxy Manager | `:80`, `:443`, admin `:8181` | LAN HTTPS |
| Uptime Kuma | `:3001` | |
| NetAlertX | `:20211` | |
| Omada Controller | `:8043` (HTTPS), `:8088`, discovery ports | host network |
| Backrest | `127.0.0.1:9898` only (SSH tunnel) | |
| Beszel | `:8090` | |
| Vikunja | `:3456` | |
| homelab-agent | `127.0.0.1:9101` | `/status`, `/healthz` — local only |
| Tailscale | host network | `tailscale0` |

## Proxy hosts (NPM)

| Domain | Destination | SSL |
|---|---|---|
| `status.example.com` | `http://192.168.0.101:3001` | Let's Encrypt |
| `netalertx.example.com` | `http://192.168.0.101:20211` | Let's Encrypt |
| `nginx.example.com` | `http://192.168.0.101:8181` | Let's Encrypt |
| `pihole.example.com` | `http://192.168.0.101:8080` | Let's Encrypt |

Certificates are wildcard (`*.example.com`) via Cloudflare DNS-01, so no inbound port 80 is needed.
The names resolve to `192.168.0.101` through Pi-hole local records (`config/pihole-custom-dns.list`).

## Tailscale

- Node `rpi-tailscale`, subnet routes `192.168.0.0/24` and `192.168.1.0/24` (approve them in the admin panel)
- `--accept-dns=false` on the Pi itself; the **tailnet DNS** (admin → DNS → Nameservers) points to the Pi's
  Tailscale IP, so clients use Pi-hole through the tunnel
- Disable key expiry for `rpi-tailscale` and consider pinning its IP — a new node gets a new address
  and the tailnet DNS setting must follow it
- `TS_DEBUG_FIREWALL_MODE=nftables` — Raspberry Pi OS uses nftables

## Outbound from the Pi

| Destination | Why |
|---|---|
| root / TLD DNS servers | Unbound recursion |
| NTP servers (by IP), UDP 123 | time — **chrony**; the router drops DSCP-EF-marked packets, which is why systemd-timesyncd never synced |
| VPS `:22` (SFTP) | offsite backups — SSH needs `IPQoS none` (the home router drops DSCP-marked packets) |
| `api.telegram.org` | alerts |
| container registries, GitHub | nightly update (`git fetch` to report new commits, image pulls), homelab-agent releases |

## Firewall

UFW is **off by choice**: with no inbound traffic from the internet it adds risk (Docker networking) without benefit.
`scripts/setup-firewall.sh` is the supported way to enable it — it installs `homelab-docker-rules.service`,
which rewrites the `DOCKER-USER` rules after every Docker restart (public: 80/443; LAN-only: admin ports).
`scripts/teardown-firewall.sh` removes everything cleanly. Never run `ufw --force enable` on its own.

## Services that are switched off

- **VNC (wayvnc)** — would accept the `pi` password over the network while SSH accepts keys only.
  Off: `sudo systemctl disable --now wayvnc wayvnc-control`. On again: `sudo raspi-config` → Interface → VNC.
- **rpcbind** (NFS helper, port 111) — not used. Off: `sudo systemctl disable --now rpcbind.socket rpcbind`.
