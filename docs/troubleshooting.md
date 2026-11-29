# Troubleshooting

# DNS Troubleshooting

## Verify Pi-hole DNS

```bash
dig google.com @127.0.0.1
```

Expected:

```text
SERVER: 127.0.0.1#53
```

---

## Verify Unbound

```bash
dig google.com @127.0.0.1 -p 5335
```

---

## Verify local DNS override

```bash
dig netalertx.example.com @127.0.0.1
```

Expected:

```text
192.168.0.101
```

---

## Problem: domain resolves public Cloudflare IP

Example:

```text
104.x.x.x
172.x.x.x
```

Cause:

- router DNS cache
- device using router DNS
- DHCP not updated

Verify resolver:

```bash
nslookup netalertx.example.com
```

If:

```text
Server: 192.168.0.1
```

then device is NOT using Pi-hole.

---

## Flush DNS cache

Linux:

```bash
sudo systemd-resolve --flush-caches
```

Windows:

```powershell
ipconfig /flushdns
```

Phone:
- disable/enable Wi-Fi

---

## Renew DHCP lease

Linux:

```bash
sudo nmcli con down "Wired connection 1"
sudo nmcli con up "Wired connection 1"
```

---

# SSL Troubleshooting

## Verify reverse proxy

```bash
curl -Ik --resolve status.example.com:443:192.168.0.101 \
https://status.example.com
```

Expected:

```text
server: openresty
```

---

## Problem: Cloudflare response instead of local service

Example:

```text
server: cloudflare
```

Cause:
- DNS bypassing Pi-hole
- domain resolving public IP

---

## Verify NPM container

```bash
docker logs nginx-proxy-manager
```

---

## Verify SSL certificates

```bash
ls ~/homelab/data/nginx-letsencrypt
```

---

## Verify local HTTPS

```bash
curl -Ik https://service.example.com
```

---

# Tailscale Troubleshooting

## Verify status

```bash
docker exec -it tailscale tailscale status
```

---

## Verify logs

```bash
docker logs tailscale
```

---

## Problem: Tailscale restarts in a loop / "You are logged out"

Cause: the node was logged out (expired node key, deleted in the admin panel) and the auth key in `.env`
is expired too. `TS_AUTH_ONCE=true` stops the loop; log in interactively:

```bash
cd ~/homelab/compose/tailscale
TS_AUTHKEY= docker compose --env-file ../../.env --env-file ../../versions.env up -d --force-recreate
docker logs tailscale 2>&1 | grep login.tailscale.com
```

Open the link, approve the subnet routes, disable key expiry for the node.

---

## Problem: slow browsing / DNS timeouts through Tailscale

The tailnet DNS server (admin → DNS → Nameservers) must be the Pi's **current** Tailscale IP
(`docker exec tailscale tailscale ip -4`). A re-added node gets a new IP.

---

## Problem: firewall warnings in `tailscale status` (iptables)

Raspberry Pi OS uses nftables: `TS_DEBUG_FIREWALL_MODE=nftables` must be set in the compose file.

---

## Problem: cannot access local services through Tailscale

Verify:

- service running
- reverse proxy working
- DNS resolution
- firewall
- subnet routes advertised

---

## Verify subnet routes

```bash
docker exec tailscale tailscale status --json | grep -A3 PrimaryRoutes
```

---

## Verify remote access

Example:

```bash
curl http://100.x.x.x:3001
```

---

# Docker Troubleshooting

## Verify all containers

```bash
docker ps
```

---

## Verify health

```bash
docker ps --format 'table {{.Names}}\t{{.Status}}'
```

---

## Restart all services

```bash
./scripts/stop-all.sh
./scripts/start-all.sh
```

---

# Monitoring Troubleshooting

## Run all checks now

```bash
make agent-status
```

## Agent service and logs

```bash
systemctl status homelab-agent
journalctl -u homelab-agent -n 50
curl -s http://127.0.0.1:9101/status
```

## No Telegram messages

```bash
homelab-agent -config /etc/homelab-agent/config.yaml test
```

The token and chat id come from `.env` (`TELEGRAM_BOT_TOKEN`, `TELEGRAM_CHAT_ID`).

---

# Backup Troubleshooting

## Verify backups

```bash
ls ~/homelab/backups
cd ~/homelab/backups/current && sha256sum -c checksums.sha256
```

---

## Run manual backup

```bash
make backup
```

---

## Verify backup content

```bash
tar -tzf ~/homelab/backups/current/uptime-kuma.tar.gz | head
```

---

## Offsite backup failed (Backrest)

- Backrest UI (:9898) → plan `homelab` → the failed operation shows the restic log
- SFTP test from the container:
  ```bash
  docker exec backrest sh -c 'echo ls | sftp -b - ovh-backup'
  ```
- If SSH hangs after connecting: `IPQoS none` is missing in `data/backrest/ssh/config`
  (the home router drops DSCP-marked packets)
- A stale lock after an interruption is removed automatically (`autoUnlock`)
