#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
HOMELAB_DIR="$(dirname "$SCRIPT_DIR")"

CRON_FILE="/tmp/homelab-cron"

mkdir -p "$HOMELAB_DIR/logs"

# Read backup schedule from .env if set, otherwise use default
BACKUP_CRON="${BACKUP_CRON:-$(grep -E '^BACKUP_CRON=' "$HOMELAB_DIR/.env" 2>/dev/null | cut -d= -f2- | head -1 || true)}"
BACKUP_CRON="${BACKUP_CRON:-0 2 * * 0}"

crontab -l 2>/dev/null > "$CRON_FILE" || true

sed -i '/# homelab-start/,/# homelab-end/d' "$CRON_FILE"

cat >> "$CRON_FILE" <<EOF

# homelab-start
# Offsite copy: Backrest (compose/backrest) ships backups/current to the OVH server at 03:30.

# Monitoring, alerts and the daily report: homelab-agent (systemd, make install-agent).
# OS security updates: unattended-upgrades. Time: chrony.

# Nightly update at 01:00: git fetch (report only) → homelab-agent updates (newer patch/minor) → backup → update →
# health check → rollback if unhealthy → Telegram report (silent when there is nothing to do)
0 1 * * * /bin/bash ${HOMELAB_DIR}/scripts/update.sh >> ${HOMELAB_DIR}/logs/update_cron.log 2>&1

# Backup — schedule from BACKUP_CRON in .env (default: weekly, Sunday 02:00; update.sh also backs up
# before every container update)
${BACKUP_CRON} /bin/bash ${HOMELAB_DIR}/scripts/backup.sh >> ${HOMELAB_DIR}/logs/backup.log 2>&1

# homelab-end
EOF

crontab "$CRON_FILE"
rm "$CRON_FILE"

echo "Cron installed:"
crontab -l

# --- Logrotate ---
LOGROTATE_CONF="/etc/logrotate.d/homelab"
if ! command -v logrotate &>/dev/null; then
  echo "logrotate not found — skipping"
elif ! sudo -n true 2>/dev/null; then
  [ -f "$LOGROTATE_CONF" ] && echo "Logrotate already installed: $LOGROTATE_CONF" \
    || echo "Logrotate NOT installed: sudo needs a password — run make install from an interactive shell"
else
  sudo tee "$LOGROTATE_CONF" > /dev/null <<LOGROTATE
${HOMELAB_DIR}/logs/*.log {
    daily
    rotate 14
    compress
    delaycompress
    missingok
    notifempty
}
LOGROTATE
  echo "Logrotate installed: $LOGROTATE_CONF"
fi
