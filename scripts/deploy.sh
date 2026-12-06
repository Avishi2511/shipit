#!/usr/bin/env bash
# ShipIt deploy script. Installed on the EC2 instance at /opt/shipit/deploy.sh.
#
#   deploy.sh deploy <image-uri>   health-check the image on a temp port, then swap it onto port 80
#   deploy.sh rollback             redeploy the previously deployed image
#
# Environment overrides (used for local testing): SHIPIT_STATE_FILE, SHIPIT_LIVE_PORT,
# SHIPIT_CANDIDATE_PORT, and SHIPIT_LOCAL_TEST=1 (skip ECR login and pull; use local images).
set -euo pipefail

STATE_FILE="${SHIPIT_STATE_FILE:-/opt/shipit/state}"
LIVE_NAME="shipit"
CANDIDATE_NAME="shipit-candidate"
LIVE_PORT="${SHIPIT_LIVE_PORT:-80}"
CANDIDATE_PORT="${SHIPIT_CANDIDATE_PORT:-8001}"
HEALTH_TRIES=10
HEALTH_DELAY=2

log() { echo "[shipit] $*"; }
die() { log "ERROR: $*" >&2; exit 1; }

read_state() { # read_state <key>
  [[ -f "$STATE_FILE" ]] || return 0
  sed -n "s/^$1=//p" "$STATE_FILE" | head -n 1
}

write_state() { # write_state <current> <previous>
  local tmp="${STATE_FILE}.tmp"
  printf 'current=%s\nprevious=%s\n' "$1" "$2" > "$tmp"
  mv "$tmp" "$STATE_FILE"
}

ecr_login() {
  local image="$1" registry region
  registry="${image%%/*}"
  region="$(echo "$registry" | cut -d. -f4)"
  aws ecr get-login-password --region "$region" \
    | docker login --username AWS --password-stdin "$registry" >/dev/null
}

wait_healthy() { # wait_healthy <port>
  local i
  for ((i = 1; i <= HEALTH_TRIES; i++)); do
    if curl -fsS --max-time 3 "http://127.0.0.1:$1/health" >/dev/null 2>&1; then
      return 0
    fi
    sleep "$HEALTH_DELAY"
  done
  return 1
}

run_container() { # run_container <name> <host-port> <image-uri>
  local sha="${3##*:}"
  docker run -d --name "$1" -p "$2:8000" -e "GIT_SHA=$sha" --restart unless-stopped "$3" >/dev/null
}

remove_container() { docker rm -f "$1" >/dev/null 2>&1 || true; }

live_is_healthy() {
  [[ "$(docker inspect -f '{{.State.Running}}' "$LIVE_NAME" 2>/dev/null || echo false)" == "true" ]] \
    && curl -fsS --max-time 3 "http://127.0.0.1:$LIVE_PORT/health" >/dev/null 2>&1
}

deploy() {
  local image="$1" current previous
  [[ "$image" == *:* ]] || die "image must include a tag: $image"
  current="$(read_state current)"
  previous="$(read_state previous)"

  if [[ "$image" == "$current" ]] && live_is_healthy; then
    log "$image is already deployed and healthy; nothing to do"
    return 0
  fi

  if [[ "${SHIPIT_LOCAL_TEST:-0}" != "1" ]]; then
    log "logging in to ECR and pulling $image"
    ecr_login "$image"
    docker pull "$image" >/dev/null
  fi

  log "starting candidate on port $CANDIDATE_PORT"
  remove_container "$CANDIDATE_NAME"
  run_container "$CANDIDATE_NAME" "$CANDIDATE_PORT" "$image"
  if ! wait_healthy "$CANDIDATE_PORT"; then
    log "candidate failed its health check; live container left untouched"
    docker logs --tail 30 "$CANDIDATE_NAME" 2>&1 || true
    remove_container "$CANDIDATE_NAME"
    exit 1
  fi
  remove_container "$CANDIDATE_NAME"

  log "candidate is healthy; swapping onto port $LIVE_PORT"
  remove_container "$LIVE_NAME"
  run_container "$LIVE_NAME" "$LIVE_PORT" "$image"
  if ! wait_healthy "$LIVE_PORT"; then
    log "new container failed on port $LIVE_PORT"
    docker logs --tail 30 "$LIVE_NAME" 2>&1 || true
    remove_container "$LIVE_NAME"
    if [[ -n "$current" ]]; then
      log "restoring previous image $current"
      run_container "$LIVE_NAME" "$LIVE_PORT" "$current" || true
    fi
    exit 1
  fi

  # Only a successful deploy moves the pointers. Re-deploying the current image keeps `previous`.
  if [[ "$image" != "$current" ]]; then
    previous="$current"
  fi
  write_state "$image" "$previous"
  log "deployed $image (previous: ${previous:-none})"
  docker image prune -f >/dev/null 2>&1 || true
}

rollback() {
  local previous
  previous="$(read_state previous)"
  [[ -n "$previous" ]] || die "no previous image recorded; cannot roll back"
  log "rolling back to $previous"
  deploy "$previous"
}

mkdir -p "$(dirname "$STATE_FILE")"

case "${1:-}" in
  deploy)   [[ $# -eq 2 ]] || die "usage: $0 deploy <image-uri>"; deploy "$2" ;;
  rollback) rollback ;;
  *)        die "usage: $0 {deploy <image-uri>|rollback}" ;;
esac
