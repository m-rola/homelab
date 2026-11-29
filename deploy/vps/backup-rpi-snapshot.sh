#!/usr/bin/env bash
set -euo pipefail

# Runs on the VPS as root (systemd timer, daily). Keeps dated, root-only copies of the Pi's
# restic repository, so a compromised Pi (or anyone holding the backup-rpi SFTP key) can delete
# the live repository but not its history: the copies are outside the SFTP chroot.
# Unchanged files are hard-linked between days (rsync --link-dest), so a day costs only new data.
#   install: see docs/disaster-recovery.md → "Offsite history on the VPS"

SRC=/srv/sftp/backup-rpi/restic
DST=/srv/backup-snapshots/rpi
KEEP_DAYS="${KEEP_DAYS:-30}"

install -d -m 700 -o root -g root /srv/backup-snapshots "$DST"

today=$(date -u +%F)
prev=$(find "$DST" -mindepth 1 -maxdepth 1 -type d -name '20*' ! -name "$today" | sort | tail -1)
tmp="$DST/.incoming-$today"
rm -rf -- "$tmp"

link=()
[[ -n "$prev" ]] && link=(--link-dest="$prev")
rsync -a --delete "${link[@]}" "$SRC"/ "$tmp"/

rm -rf -- "${DST:?}/$today"
mv -T -- "$tmp" "$DST/$today"

find "$DST" -mindepth 1 -maxdepth 1 -type d -name '20*' -mtime +"$KEEP_DAYS" -exec rm -rf -- {} +
echo "snapshot $DST/$today ($(du -sh "$DST/$today" | cut -f1)), $(find "$DST" -mindepth 1 -maxdepth 1 -type d -name '20*' | wc -l) kept"
