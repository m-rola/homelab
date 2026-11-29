#!/usr/bin/env bash
set -euo pipefail

# Installs or upgrades homelab-agent (https://github.com/m-rola/homelab-agent) as a systemd service.
# Version: HOMELAB_AGENT_VERSION in versions.env. Config: config/homelab-agent.yaml.
#   sudo bash scripts/install-agent.sh
# The agent replaces the cron jobs healthcheck.sh, monitor.sh and rpi-report.sh
# (re-run install-cron.sh as the normal user afterwards to drop them).

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
HOMELAB_DIR="$(dirname "$SCRIPT_DIR")"

LOG_FILE="$HOMELAB_DIR/logs/install-agent.log"
mkdir -p "$HOMELAB_DIR/logs"

log() { echo "[$(date '+%Y-%m-%d %H:%M:%S')] $*" | tee -a "$LOG_FILE"; }

if [[ $EUID -ne 0 ]]; then
  echo "Run as root: sudo bash $0"
  exit 1
fi

REPO="m-rola/homelab-agent"
VERSION=$(grep -E '^HOMELAB_AGENT_VERSION=' "$HOMELAB_DIR/versions.env" | cut -d= -f2- || true)
[[ -n "$VERSION" ]] || { log "HOMELAB_AGENT_VERSION missing in versions.env"; exit 1; }

case "$(uname -m)" in
  aarch64|arm64) ARCH=arm64 ;;
  x86_64|amd64)  ARCH=amd64 ;;
  *) log "Unsupported architecture: $(uname -m)"; exit 1 ;;
esac

# The service runs as the owner of the homelab directory (member of the docker group).
SERVICE_USER=$(stat -c %U "$HOMELAB_DIR")

TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

BASE="https://github.com/$REPO/releases/download/$VERSION"
log "Downloading homelab-agent $VERSION ($ARCH)"
curl -fsSL -o "$TMP/homelab-agent-linux-$ARCH" "$BASE/homelab-agent-linux-$ARCH"
curl -fsSL -o "$TMP/checksums.txt" "$BASE/checksums.txt"
(cd "$TMP" && grep " homelab-agent-linux-$ARCH\$" checksums.txt | sha256sum -c - >/dev/null) \
  || { log "Checksum mismatch — aborting"; exit 1; }
install -m 755 "$TMP/homelab-agent-linux-$ARCH" /usr/local/bin/homelab-agent
log "Installed /usr/local/bin/homelab-agent ($(/usr/local/bin/homelab-agent version))"

install -d -m 755 /etc/homelab-agent
CONFIG=/etc/homelab-agent/config.yaml
if [[ -f "$CONFIG" ]]; then
  # keep a heartbeat URL that was set only on this machine
  HEARTBEAT=$(grep -E '^  url: "?https?://' "$CONFIG" | head -1 || true)
  install -m 644 "$HOMELAB_DIR/config/homelab-agent.yaml" "$CONFIG"
  [[ -n "$HEARTBEAT" ]] && sed -i "s#^  url: \"\"#$HEARTBEAT#" "$CONFIG"
else
  install -m 644 "$HOMELAB_DIR/config/homelab-agent.yaml" "$CONFIG"
fi
sed -i "s#/home/pi/homelab#$HOMELAB_DIR#g" "$CONFIG"
log "Config: $CONFIG"

curl -fsSL -o "$TMP/homelab-agent.service" \
  "https://raw.githubusercontent.com/$REPO/$VERSION/deploy/homelab-agent.service"
sed -i "s/^User=.*/User=$SERVICE_USER/" "$TMP/homelab-agent.service"
install -m 644 "$TMP/homelab-agent.service" /etc/systemd/system/homelab-agent.service

log "Checking (as $SERVICE_USER)"
sudo -u "$SERVICE_USER" /usr/local/bin/homelab-agent -config "$CONFIG" check || log "Some checks fail — see above"

systemctl daemon-reload
systemctl enable homelab-agent >/dev/null 2>&1
systemctl restart homelab-agent
sleep 3
if systemctl is-active --quiet homelab-agent; then
  log "homelab-agent is running"
else
  log "homelab-agent did not start — journalctl -u homelab-agent"
  exit 1
fi

echo
echo "Next: as $SERVICE_USER run 'bash $SCRIPT_DIR/install-cron.sh' to drop the old monitoring cron jobs."
