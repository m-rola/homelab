# Adding New Service

## Goal

Add a new Docker service to the homelab in a consistent and maintainable way.

---

# Recommended Structure

Create:

```text
compose/<service-name>/
```

Example:

```text
compose/grafana/
```

---

# 1. Create Compose Directory

```bash
mkdir -p ~/homelab/compose/grafana
cd ~/homelab/compose/grafana
```

---

# 2. Create Data Directory

```bash
mkdir -p ~/homelab/data/grafana
```

---

# 3. Create docker-compose.yml

Example:

```yaml
services:
  grafana:
    image: grafana/grafana:latest

    container_name: grafana

    restart: unless-stopped

    ports:
      - "3000:3000"

    volumes:
      - ../../data/grafana:/var/lib/grafana

    networks:
      - homelab

networks:
  homelab:
    external: true
```

---

# 4. Start Service

```bash
docker compose --env-file ../../.env up -d
```

Verify:

```bash
docker ps
```

---

# 5. Add Reverse Proxy

In Nginx Proxy Manager:

| Setting | Value |
|---|---|
| Domain | grafana.example.com |
| Forward Hostname | 192.168.0.101 |
| Forward Port | 3000 |

Enable:

- SSL
- Force SSL
- HTTP/2

---

# 6. Add Local DNS

In Pi-hole:

```text
Local DNS Records
```

Add:

```text
grafana.example.com -> 192.168.0.101
```

## Local `.lan` names (no port, no HTTPS)

Apps on the LAN only (e.g. `app.lan`, `beszel.lan`) are not NPM Proxy Hosts:

1. Pi-hole 6 keeps the record in `dns.hosts` (the web UI's Local DNS Records). From the shell:
   `docker exec pihole pihole-FTL --config dns.hosts` shows the list; set it again with the new entry added.
2. If the app has its own port, add a `server` block to `config/nginx-custom/http.conf` (git-ignored; start from
   `http.conf.example`), then copy it into NPM and reload:

```bash
docker exec -i nginx-proxy-manager sh -c 'mkdir -p /data/nginx/custom && cat > /data/nginx/custom/http.conf && nginx -t && nginx -s reload' \
  < ~/homelab/config/nginx-custom/http.conf
```

NPM includes `/data/nginx/custom/http.conf` in its `http` block; it does not show in the NPM UI.

---

# 7. Test

```bash
curl -Ik --resolve grafana.example.com:443:192.168.0.101 \
https://grafana.example.com
```

---

# 8. Register the service

- add it to `scripts/services.sh` (start / stop / update use this list)
- add its version to `versions.env` (`GRAFANA_VERSION=11.3.0`) and use it in the compose file as
  `image: grafana/grafana:${GRAFANA_VERSION}` — `homelab-agent updates` then keeps it current automatically
- add the container name to `expect_running` in `config/homelab-agent.yaml`, then `make install-agent`

---

# 9. Add Backup Support

In `scripts/backup.sh` (third argument: a container to pause while its data is archived — use it for SQLite
or other databases; empty for plain config):

```bash
backup_folder "grafana" "$DATA/grafana" "grafana"
```

Exclude anything that can be downloaded or rebuilt (caches, logs, firmware) with `"--exclude=…"`
arguments, and add a matching `case` entry to `scripts/restore.sh`.
The offsite copy (Backrest) picks the new archive up automatically.

---

# 10. Add Healthcheck

Example:

```yaml
healthcheck:
  test: ["CMD-SHELL", "curl -fsS http://127.0.0.1:3000 >/dev/null || exit 1"]
  interval: 30s
  timeout: 10s
  retries: 5
  start_period: 30s
```

homelab-agent alerts when the container turns `unhealthy`. Optionally add an Uptime Kuma monitor
for its URL (availability history).

---

# 11. Add Documentation

Update:

- docs/services.md
- docs/network.md (port, proxy host)
- docs/architecture.md (diagram)
- README (stack table)

---

# Recommended Rules

## Use persistent storage

Always mount:

```text
../../data/<service>
```

---

## Use restart policy

```yaml
restart: unless-stopped
```

---

## Prefer reverse proxy over direct ports

Preferred:

```text
https://service.example.com
```

instead of:

```text
http://192.168.0.101:3000
```

---

## Prefer internal Docker networks

Avoid exposing admin ports to entire LAN unless necessary.

---

# Verification Checklist

| Check | Status |
|---|---|
| Container running | ☐ |
| Healthcheck healthy | ☐ |
| Reverse proxy works | ☐ |
| SSL works | ☐ |
| Local DNS works | ☐ |
| In `services.sh`, `versions.env` | ☐ |
| In agent `expect_running` | ☐ |
| Backup + restore case configured | ☐ |
| Docs updated | ☐ |

