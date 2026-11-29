#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
HOMELAB_DIR="$(dirname "$SCRIPT_DIR")"
COMPOSE_DIR="$HOMELAB_DIR/compose"

# shellcheck source=scripts/services.sh
source "$SCRIPT_DIR/services.sh"

# versions.auto.env: newer patch/minor versions chosen by homelab-agent updates (gitignored)
# versions.local.env: versions pinned by update.sh after a failed update (gitignored)
LOCAL_PINS=()
[[ -f "$HOMELAB_DIR/versions.auto.env" ]] && LOCAL_PINS+=(--env-file "$HOMELAB_DIR/versions.auto.env")
[[ -f "$HOMELAB_DIR/versions.local.env" ]] && LOCAL_PINS+=(--env-file "$HOMELAB_DIR/versions.local.env")

for dir in "${SERVICES[@]}"; do
  echo "Starting $dir..."
  docker compose \
    --env-file "$HOMELAB_DIR/.env" \
    --env-file "$HOMELAB_DIR/versions.env" \
    "${LOCAL_PINS[@]}" \
    -f "$COMPOSE_DIR/$dir/docker-compose.yml" \
    up -d
done
