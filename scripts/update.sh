#!/usr/bin/env bash
set -euo pipefail

# Nightly update (cron 01:00, also `make update`):
#   1. `homelab-agent updates`: newer patch/minor image versions (>= 3 days old) go to
#      versions.auto.env, which overrides versions.env; majors are reported once.
#      The repository is NOT pulled automatically (code from GitHub would run here as root-equivalent):
#      `git fetch` only checks for new commits and the report says so — you run `git pull` yourself.
#   2. find services whose running image differs from the wanted one
#   3. backup.sh first — abort everything if it fails
#   4. per service: pull, restart, wait until healthy; if not → roll back to the previous version
#      and pin it in versions.local.env (gitignored) so the next night does not retry it
#   5. one Telegram report: what changed, what was rolled back, what is pinned
# Nothing to do → no message.

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
HOMELAB_DIR="$(dirname "$SCRIPT_DIR")"
COMPOSE_DIR="$HOMELAB_DIR/compose"
LOCAL_PINS="$HOMELAB_DIR/versions.local.env"
AUTO_VERSIONS="$HOMELAB_DIR/versions.auto.env"
MAJORS_SEEN="$HOMELAB_DIR/logs/.majors-reported"
AGENT=/usr/local/bin/homelab-agent
HEALTH_TIMEOUT="${HEALTH_TIMEOUT:-300}"

mkdir -p "$HOMELAB_DIR/logs"
LOG_FILE="$HOMELAB_DIR/logs/update.log"

log() { echo "[$(date '+%Y-%m-%d %H:%M:%S')] $*" | tee -a "$LOG_FILE"; }

trap 'log "Update script error (unexpected)"; "$SCRIPT_DIR/telegram.sh" "❌ Update FAILED on rpi — check $LOG_FILE" >/dev/null 2>&1 || true' ERR

log "========== UPDATE START =========="

# 1. New commits on GitHub? Only fetched (no code from the network is executed) and reported.
NEW_COMMITS=""
if git -C "$HOMELAB_DIR" fetch -q origin >>"$LOG_FILE" 2>&1; then
  upstream=$(git -C "$HOMELAB_DIR" rev-parse --abbrev-ref --symbolic-full-name '@{u}' 2>/dev/null || echo origin/master)
  count=$(git -C "$HOMELAB_DIR" rev-list --count "HEAD..$upstream" 2>/dev/null || echo 0)
  if (( count > 0 )); then
    NEW_COMMITS="📥 $count new commit(s) in the repository — review and run: cd $HOMELAB_DIR && git pull
$(git -C "$HOMELAB_DIR" log --format='  • %s' -3 "HEAD..$upstream")"
  fi
else
  log "git fetch failed (offline?) — skipping the repository check"
fi

# shellcheck source=scripts/services.sh
source "$SCRIPT_DIR/services.sh"

# later files win: versions.env < versions.auto.env (automatic) < versions.local.env (rollback pins)
set_env_args() {
  env_args=(--env-file "$HOMELAB_DIR/.env" --env-file "$HOMELAB_DIR/versions.env")
  [[ -f "$AUTO_VERSIONS" ]] && env_args+=(--env-file "$AUTO_VERSIONS")
  [[ -f "$LOCAL_PINS" ]] && env_args+=(--env-file "$LOCAL_PINS")
  return 0
}

REPORT=()
[[ -n "$NEW_COMMITS" ]] && REPORT+=("$NEW_COMMITS")

# 1b. Newer image versions — exit 0: fine, 1: some images could not be checked (others still
# updated), 2+: nothing was decided (files unreadable, agent too old)
agent_rc=0
"$AGENT" updates -versions "$HOMELAB_DIR/versions.env" -compose "$COMPOSE_DIR" \
  -auto "$AUTO_VERSIONS" -pins "$LOCAL_PINS" > "$HOMELAB_DIR/logs/updates.out" 2>>"$LOG_FILE" || agent_rc=$?
cat "$HOMELAB_DIR/logs/updates.out" >> "$LOG_FILE"
if (( agent_rc <= 1 )); then
  touch "$MAJORS_SEEN"
  while read -r kind var image from to note; do
    case "$kind" in
      MAJOR)  # report each major once
        if ! grep -qx "$image $to" "$MAJORS_SEEN"; then
          REPORT+=("ℹ️ $image $to available (major, now $from) — bump $var in versions.env after reading the release notes")
          echo "$image $to" >> "$MAJORS_SEEN"
        fi ;;
      ERROR)  REPORT+=("⚠️ version check for $image failed: $note") ;;
    esac      # UPDATE is applied below; PINNED and SKIP need nothing
  done < "$HOMELAB_DIR/logs/updates.out"
else
  log "homelab-agent updates failed (exit $agent_rc) — using the versions already chosen"
  REPORT+=("⚠️ automatic version check failed (homelab-agent updates, exit $agent_rc) — see $LOG_FILE")
fi
set_env_args

compose() {
  local service=$1; shift
  docker compose "${env_args[@]}" -f "$COMPOSE_DIR/$service/docker-compose.yml" "$@"
}

# images the compose file wants vs images its containers run
wanted_images() { compose "$1" config --images 2>/dev/null | sort -u; }
running_images() {
  local id
  for id in $(compose "$1" ps -q 2>/dev/null); do
    docker inspect --format '{{.Config.Image}}' "$id"
  done | sort -u
}

# the *_VERSION variable used by a service's image line, e.g. PIHOLE_VERSION
# shellcheck disable=SC2016  # literal ${...} in the pattern
version_var() { grep -oE '\$\{[A-Z0-9_]+_VERSION\}' "$COMPOSE_DIR/$1/docker-compose.yml" | head -1 | tr -d '${}' || true; }

# waits until every container of the service is healthy (or running, without a health check)
wait_healthy() {
  local service=$1 deadline=$((SECONDS + HEALTH_TIMEOUT)) id state health all_ok
  while (( SECONDS < deadline )); do
    all_ok=true
    for id in $(compose "$service" ps -q 2>/dev/null); do
      state=$(docker inspect --format '{{.State.Status}}' "$id")
      health=$(docker inspect --format '{{if .State.Health}}{{.State.Health.Status}}{{else}}none{{end}}' "$id")
      if [[ "$state" != running || "$health" == unhealthy ]]; then
        [[ "$state" == exited || "$health" == unhealthy ]] && return 1
        all_ok=false
      elif [[ "$health" == starting ]]; then
        all_ok=false
      fi
    done
    $all_ok && return 0
    sleep 5
  done
  return 1
}

pin() {  # pin VAR=value in versions.local.env
  local var=$1 value=$2
  touch "$LOCAL_PINS"
  sed -i "/^${var}=/d" "$LOCAL_PINS"
  echo "${var}=${value}" >> "$LOCAL_PINS"
}

# 2. What changed?
CHANGED=()
for service in "${SERVICES[@]}"; do
  [[ -f "$COMPOSE_DIR/$service/docker-compose.yml" ]] || continue
  if [[ "$(wanted_images "$service")" != "$(running_images "$service")" ]]; then
    CHANGED+=("$service")
  fi
done

wanted_agent=$(grep -E '^HOMELAB_AGENT_VERSION=' "$HOMELAB_DIR/versions.env" | cut -d= -f2- || true)
installed_agent=$(/usr/local/bin/homelab-agent version 2>/dev/null || echo none)
if [[ -n "$wanted_agent" && "$wanted_agent" != "$installed_agent" ]]; then
  REPORT+=("ℹ️ homelab-agent $installed_agent → $wanted_agent available: run make install-agent")
fi

if (( ${#CHANGED[@]} == 0 )); then
  log "No image changes"
else
  log "Services to update: ${CHANGED[*]}"

  # 3. Backup gate
  if "$SCRIPT_DIR/backup.sh" >>"$LOG_FILE" 2>&1; then
    log "Pre-update backup OK"
  else
    log "Backup FAILED — aborting update"
    "$SCRIPT_DIR/telegram.sh" "❌ rpi update aborted: pre-update backup failed (${CHANGED[*]})" >/dev/null 2>&1 || true
    exit 1
  fi

  # 4. Update one service at a time
  for service in "${CHANGED[@]}"; do
    old_image=$(running_images "$service" | head -1)
    new_image=$(wanted_images "$service" | head -1)
    old_tag=${old_image##*:}
    new_tag=${new_image##*:}
    log "Updating $service: ${old_tag:-none} → $new_tag"

    if compose "$service" pull -q >>"$LOG_FILE" 2>&1 \
       && compose "$service" up -d --remove-orphans >>"$LOG_FILE" 2>&1 \
       && wait_healthy "$service"; then
      log "$service OK"
      REPORT+=("✅ $service ${old_tag:-new} → $new_tag")
      continue
    fi

    log "$service FAILED health check"
    var=$(version_var "$service")
    if [[ -n "$old_tag" && -n "$var" && "$old_tag" != "$new_tag" ]]; then
      pin "$var" "$old_tag"
      set_env_args
      if compose "$service" up -d --remove-orphans >>"$LOG_FILE" 2>&1 && wait_healthy "$service"; then
        log "$service rolled back to $old_tag"
        REPORT+=("↩️ $service $new_tag failed the health check — rolled back to $old_tag (pinned in versions.local.env)")
      else
        log "$service rollback FAILED"
        REPORT+=("❌ $service: $new_tag unhealthy and rollback to $old_tag failed — check now")
      fi
    else
      REPORT+=("❌ $service $new_tag is unhealthy (no previous version to roll back to)")
    fi
  done

  # unused images older than a week (old versions stay available for a manual rollback for 7 days)
  log "Docker cleanup"
  docker image prune -a -f --filter "until=168h" >>"$LOG_FILE" 2>&1 || true
fi

# 5. Report (pins are repeated every night so they are not forgotten)
if [[ -s "$LOCAL_PINS" ]]; then
  REPORT+=("📌 Pinned after a failed update: $(paste -sd ' ' "$LOCAL_PINS") — remove from versions.local.env once fixed")
fi

log "=========== UPDATE END ==========="

if (( ${#REPORT[@]} > 0 )); then
  "$SCRIPT_DIR/telegram.sh" "🔄 rpi — nightly update
$(printf '%s\n' "${REPORT[@]}")" >/dev/null
fi
