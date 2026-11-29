#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
HOMELAB_DIR="$(dirname "$SCRIPT_DIR")"

CRON_FILE="/tmp/homelab-cron"

mkdir -p "$HOMELAB_DIR/logs"

# Read backup schedule from .env if set, otherwise use default
BACKUP_CRON="${BACKUP_CRON:-$(grep -E '^BACKUP_CRON=' "$HOMELAB_DIR/.env" 2>/dev/null | cut -d= -f2- | head -1 || true)}"
BACKUP_CRON="${BACKUP_CRON:-0 2 * * *}"

# Monitoring: homelab-agent (systemd, scripts/install-agent.sh) replaces the alert scripts and the
# daily report. Without the agent, the old scripts are scheduled as a fallback.
if systemctl is-active --quiet homelab-agent 2>/dev/null; then
  MONITORING_JOBS="# Monitoring, alerts and the daily report: homelab-agent (systemd service)

"
else
  MONITORING_JOBS="# Every 5 min — quick watchdog: sends Telegram if load/disk/temp/DNS/container bad
*/5 * * * * /bin/bash ${HOMELAB_DIR}/scripts/healthcheck.sh >> ${HOMELAB_DIR}/logs/healthcheck.log 2>&1

# Every 15 min — stateful alerts (fires once per event, sends recovery message)
*/15 * * * * /bin/bash ${HOMELAB_DIR}/scripts/monitor.sh >> ${HOMELAB_DIR}/logs/monitor.log 2>&1

# Daily RPi report at 09:00
0 9 * * * /bin/bash ${HOMELAB_DIR}/scripts/rpi-report.sh >> ${HOMELAB_DIR}/logs/cron.log 2>&1

"
fi

crontab -l 2>/dev/null > "$CRON_FILE" || true

sed -i '/# homelab-start/,/# homelab-end/d' "$CRON_FILE"

cat >> "$CRON_FILE" <<EOF

# homelab-start
# Offsite copy: Backrest (compose/backrest) ships backups/current to the OVH server at 03:30.

${MONITORING_JOBS}# Daily OS package list refresh at 00:30
30 0 * * * /bin/bash ${HOMELAB_DIR}/scripts/os-update.sh >> ${HOMELAB_DIR}/logs/os-update.log 2>&1

# Daily Docker services update at 01:00
0 1 * * * /bin/bash ${HOMELAB_DIR}/scripts/update.sh >> ${HOMELAB_DIR}/logs/update_cron.log 2>&1

# New image versions are announced by Diun (compose/diun) — no cron job needed.

# Backup — schedule from BACKUP_CRON in .env (default: daily at 02:00)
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
