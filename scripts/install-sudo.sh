#!/usr/bin/env bash
set -euo pipefail

# Installs /usr/local/sbin/homelab-tar and lets the homelab user run only that without a password
# (needed by the unattended backup). Removes the old "NOPASSWD: /usr/bin/tar" rule.
#   sudo bash scripts/install-sudo.sh      (or: make install-sudo)

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
HOMELAB_DIR="$(dirname "$SCRIPT_DIR")"

if [[ $EUID -ne 0 ]]; then
  echo "Run as root: sudo bash $0"
  exit 1
fi

USER_NAME=$(stat -c %U "$HOMELAB_DIR")
DATA_ROOT=$(realpath "$HOMELAB_DIR/data")

sed "s#@DATA_ROOT@#$DATA_ROOT#" "$SCRIPT_DIR/homelab-tar" > /usr/local/sbin/homelab-tar.new
chown root:root /usr/local/sbin/homelab-tar.new
chmod 755 /usr/local/sbin/homelab-tar.new
mv -f /usr/local/sbin/homelab-tar.new /usr/local/sbin/homelab-tar

rule="$USER_NAME ALL=(root) NOPASSWD: /usr/local/sbin/homelab-tar"
tmp=$(mktemp)
echo "$rule" > "$tmp"
visudo -cf "$tmp" >/dev/null
install -m 440 -o root -g root "$tmp" /etc/sudoers.d/homelab-backup
rm -f "$tmp"

echo "Installed /usr/local/sbin/homelab-tar (data: $DATA_ROOT)"
echo "/etc/sudoers.d/homelab-backup: $rule"
