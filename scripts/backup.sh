#!/usr/bin/env bash
set -euo pipefail

# Nightly local backup of service data into backups/<date>/ (one .tar.gz per service).
# backups/current/ always holds the newest backup (hard links) — Backrest ships it offsite.
#
# Consistency:
#   - SQLite services (Uptime Kuma, NetAlertX, Vikunja) are paused for the few seconds their tar takes.
#   - Pi-hole: settings, lists and local DNS via the built-in Teleporter export; the large
#     databases (gravity.db is rebuilt from the lists, pihole-FTL.db is query history) are skipped.
#   - Pi-hole's downloaded blocklists (listsCache) are skipped — they are downloaded again.
#   - Omada: device firmware and MongoDB diagnostics are skipped. Enable Omada's own
#     auto backup (Settings → Maintenance → Auto Backup) for a guaranteed-consistent copy.
# Archives use `gzip --rsyncable`, so the offsite restic repository deduplicates day to day.

DATE=$(date +%Y-%m-%d_%H-%M)

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
HOMELAB_DIR="$(dirname "$SCRIPT_DIR")"
DATA="$HOMELAB_DIR/data"

# Config — set in .env to override defaults
_env_val() { grep -E "^${1}=" "$HOMELAB_DIR/.env" 2>/dev/null | cut -d= -f2- | head -1 || true; }

BACKUP_RETENTION_DAYS="${BACKUP_RETENTION_DAYS:-$(_env_val BACKUP_RETENTION_DAYS)}"
BACKUP_RETENTION_DAYS="${BACKUP_RETENTION_DAYS:-30}"

_custom_root="$(_env_val BACKUP_ROOT)"
BACKUP_ROOT="${BACKUP_ROOT:-${_custom_root:-$HOMELAB_DIR/backups}}"
unset _custom_root; unset -f _env_val

BACKUP_DIR="$BACKUP_ROOT/$DATE"
LOG_FILE="$HOMELAB_DIR/logs/backup.log"
mkdir -p "$HOMELAB_DIR/logs"

TAR_HELPER=/usr/local/sbin/homelab-tar
if ! sudo -n "$TAR_HELPER" --check >/dev/null 2>&1; then
  echo "ERROR: $TAR_HELPER is not allowed without a password — backup cannot run unattended."
  echo "Fix: sudo bash $SCRIPT_DIR/install-sudo.sh   (or: make install-sudo)"
  exit 1
fi

mkdir -p "$BACKUP_DIR"

log() {
  echo "[$(date '+%Y-%m-%d %H:%M:%S')] $1" | tee -a "$LOG_FILE"
}

PAUSED=""
resume() { [ -n "$PAUSED" ] && docker unpause "$PAUSED" >/dev/null 2>&1; PAUSED=""; }

trap 'resume; log "BACKUP FAILED"; "$SCRIPT_DIR/telegram.sh" "❌ Backup FAILED on rpi — check $LOG_FILE" 2>/dev/null || true' ERR

# backup_folder NAME SOURCE [CONTAINER_TO_PAUSE] [tar options...]
backup_folder() {
  local name=$1 source=$2 pause=${3:-}
  shift 3 || shift $#

  if [[ ! -d "$source" ]]; then
    log "Skipping $name — $source not found"
    return 0
  fi

  if [[ -n "$pause" ]] && docker ps --format '{{.Names}}' | grep -qx "$pause"; then
    docker pause "$pause" >/dev/null && PAUSED="$pause"
  fi

  log "Backing up $name${PAUSED:+ (paused $PAUSED)}"

  # sudo only reads the data; the archive is written by this user (hard links in backups/current
  # are not allowed to files owned by root when fs.protected_hardlinks=1)
  set +e
  sudo -n "$TAR_HELPER" "$source" "$@" | gzip --rsyncable > "$BACKUP_DIR/$name.tar.gz"
  local tar_exit=${PIPESTATUS[0]}
  set -e
  resume

  if [[ "$tar_exit" -gt 1 ]]; then
    log "$name failed with tar exit code $tar_exit"
    exit "$tar_exit"
  fi
  [[ "$tar_exit" -eq 1 ]] && log "$name completed with warnings"

  log "$name completed ($(du -sh "$BACKUP_DIR/$name.tar.gz" | awk '{print $1}'))"
}

backup_pihole_teleporter() {
  if ! docker ps --format '{{.Names}}' | grep -qx pihole; then
    log "Skipping pihole-teleporter — container not running"
    return 0
  fi
  log "Backing up pihole-teleporter"
  local file
  file=$(docker exec -w /tmp pihole sh -c 'rm -f /tmp/*_teleporter_*.zip; pihole-FTL --teleporter >/dev/null 2>&1; ls /tmp/*_teleporter_*.zip')
  docker cp "pihole:$file" "$BACKUP_DIR/pihole-teleporter.zip" >/dev/null
  docker exec pihole rm -f "$file"
  log "pihole-teleporter completed ($(du -sh "$BACKUP_DIR/pihole-teleporter.zip" | awk '{print $1}'))"
}

log "========== BACKUP START =========="

backup_pihole_teleporter
backup_folder "pihole"            "$DATA/pihole/etc-pihole" "" \
  "--exclude=*.db" "--exclude=*.db-*" "--exclude=*.db.*" "--exclude=*.zip" "--exclude=*.log*" \
  "--exclude=*/listsCache/*"
backup_folder "nginx"             "$DATA/nginx" "" "--exclude=*/logs/*"
backup_folder "nginx-letsencrypt" "$DATA/nginx-letsencrypt" ""
backup_folder "uptime-kuma"       "$DATA/uptime-kuma" "uptime-kuma"
backup_folder "netalertx"         "$DATA/netalertx" "NetAlertX"
backup_folder "tailscale"         "$DATA/tailscale" ""
backup_folder "omada"             "$DATA/omada/data" "" \
  "--exclude=*/device-firmware/*" "--exclude=*/diagnostic.data/*" "--exclude=*/WiredTigerPreplog.*"
backup_folder "beszel"            "$DATA/beszel/hub" "beszel"
backup_folder "vikunja"           "$DATA/vikunja" "vikunja"
backup_folder "backrest-config"   "$DATA/backrest/config" ""
backup_folder "crowdsec-config"   "$DATA/crowdsec/config" ""
cp "$HOMELAB_DIR/.env" "$BACKUP_DIR/env" && chmod 600 "$BACKUP_DIR/env"
# The user's crontab; mode 600, because entries may contain private URLs
if (umask 077; crontab -l > "$BACKUP_DIR/crontab" 2>/dev/null); then
  log "crontab completed"
else
  rm -f "$BACKUP_DIR/crontab"
  log "Skipping crontab — none for this user"
fi

log "Verifying archives"
for archive in "$BACKUP_DIR"/*.tar.gz; do
  if ! tar -tzf "$archive" >/dev/null 2>&1; then
    log "CORRUPT: $(basename "$archive")"
    "$SCRIPT_DIR/telegram.sh" "❌ Backup CORRUPT: $(basename "$archive") on rpi" || true
    exit 1
  fi
done
log "All archives OK"

log "Generating checksums"
(cd "$BACKUP_DIR" && sha256sum ./*.tar.gz ./*.zip > checksums.sha256)

# backups/current = newest backup (hard links, no extra space) — the path Backrest backs up
rm -rf "$BACKUP_ROOT/current"   # a partial copy from a failed run is replaced too
cp -al "$BACKUP_DIR" "$BACKUP_ROOT/current"

log "Cleaning old backups older than $BACKUP_RETENTION_DAYS days"
find "$BACKUP_ROOT" -mindepth 1 -maxdepth 1 -type d -name '20*' \
  -mtime +"$BACKUP_RETENTION_DAYS" -exec rm -rf {} \;

TOTAL=$(du -sh "$BACKUP_DIR" | awk '{print $1}')

log "Backup saved in: $BACKUP_DIR"
log "Total backup size: $TOTAL"
log "=========== BACKUP END ==========="

echo ""
echo "Backup completed:"
echo "$BACKUP_DIR"

# No Telegram message on success: homelab-agent reports the backup age every morning and alerts
# when it is too old; failures above send their own message.
