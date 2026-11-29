# Services

Canonical list: [`scripts/services.sh`](../scripts/services.sh). Versions: [`versions.env`](../versions.env).

| Service | Purpose | Ports | Data | In backup | Notes |
|---|---|---|---|---|---|
| Unbound | Recursive DNS resolver | 5335 | `data/unbound` | yes | upstream for Pi-hole |
| Pi-hole | DNS, ad-blocking, local records | 53, 8080 | `data/pihole/etc-pihole` | Teleporter export + config (no databases) | `gravity.db` is rebuilt from the lists after restore |
| Nginx Proxy Manager | Reverse proxy, Let's Encrypt (DNS-01) | 80, 443, 8181 | `data/nginx`, `data/nginx-letsencrypt` | yes (logs excluded) | |
| Uptime Kuma | Availability, push monitor for the agent | 3001 | `data/uptime-kuma` | yes, paused during backup | SQLite |
| NetAlertX | New devices on the LAN | 20211 | `data/netalertx` | yes, paused during backup | SQLite |
| Tailscale | Remote access, subnet router | host | `data/tailscale` | yes | `TS_AUTH_ONCE=true`, nftables firewall mode |
| Omada Controller | TP-Link access points | 8043 (host) | `data/omada` | database (firmware and diagnostics excluded) | ~1.5 GB RAM; enable its own Auto Backup too |
| Backrest | Offsite backups (restic) | 9898 | `data/backrest` | config only | SSH config in `data/backrest/ssh` |
| Diun | New image versions → Telegram | — | `data/diun` | no (cache) | daily 08:00 |
| Beszel | Metrics hub + agent | 8090 | `data/beszel/hub` | yes, paused during backup | agent talks to the hub over a unix socket |
| homelab-agent | Checks, alerts, daily report | 9101 | `/var/lib/homelab-agent` | no (state only) | systemd, not Docker; config `config/homelab-agent.yaml` |
| CrowdSec | Intrusion detection | — | `data/crowdsec` | config | **disabled** — no inbound traffic |

## Web UIs (LAN / Tailscale)

| UI | Address |
|---|---|
| Pi-hole | `http://192.168.0.101:8080/admin` |
| Nginx Proxy Manager | `http://192.168.0.101:8181` |
| Uptime Kuma | `http://192.168.0.101:3001` |
| NetAlertX | `http://192.168.0.101:20211` |
| Omada | `https://192.168.0.101:8043` |
| Backrest | `http://192.168.0.101:9898` |
| Beszel | `http://192.168.0.101:8090` |
| homelab-agent status | `http://192.168.0.101:9101/status` |
