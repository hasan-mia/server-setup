#!/usr/bin/env bash
# =====================================================================
# Server-side Docker deploy with health check + automatic rollback.
# Installed by setup-docker.sh as /usr/local/bin/docker-deploy
# (called over SSH by the GitHub Actions workflow, but works by hand too)
#
# Usage:
#   docker-deploy <app_dir> <image> [health_url]
#
# Example:
#   docker-deploy apps/myapp ghcr.io/me/myapp:3f2a1b http://127.0.0.1:3000/health
#
# Expects in <app_dir> (relative paths are relative to $HOME):
#   docker-compose.yml   uses   image: ${IMAGE}
#   .env                 runtime secrets (never in git)
#
# Env overrides:  HEALTH_TIMEOUT=90   (seconds to wait for healthy)
#
# Manual rollback:  docker-deploy apps/myapp "$(cat apps/myapp/.image.prev)"
# =====================================================================
set -eo pipefail

APP_DIR="$1"
IMAGE="$2"
HEALTH_URL="${3:-}"
HEALTH_TIMEOUT="${HEALTH_TIMEOUT:-90}"

if [ -z "$APP_DIR" ] || [ -z "$IMAGE" ]; then
  echo "Usage: docker-deploy <app_dir> <image> [health_url]"
  exit 1
fi

cd "$APP_DIR"
[ -f docker-compose.yml ] || { echo "docker-compose.yml not found in $PWD"; exit 1; }
[ -f .env ] || { echo ".env not found in $PWD (create it first: runtime secrets)"; exit 1; }

# one deploy at a time
exec 9>.deploy.lock
flock -n 9 || { echo "Another deploy is running, aborting."; exit 1; }

PREV=$(cat .image 2>/dev/null || true)
echo "Previous image: ${PREV:-none}"
echo "New image:      $IMAGE"

healthy_url() {
  [ -z "$HEALTH_URL" ] && return 0
  for _ in $(seq 1 30); do
    curl -fsS -o /dev/null --max-time 3 "$HEALTH_URL" && return 0
    sleep 2
  done
  return 1
}

# up <image> <pull-policy>
up() {
  export IMAGE="$1"
  docker compose up -d --remove-orphans --pull "$2" --wait --wait-timeout "$HEALTH_TIMEOUT"
}

if up "$IMAGE" always && healthy_url; then
  [ -n "$PREV" ] && echo "$PREV" > .image.prev
  echo "$IMAGE" > .image
  docker image prune -f >/dev/null 2>&1 || true
  echo "Deploy OK: $IMAGE"
else
  echo "Deploy FAILED. Container logs:"
  docker compose logs --tail=40 || true
  if [ -n "$PREV" ] && [ "$PREV" != "$IMAGE" ]; then
    echo "Rolling back to $PREV"
    up "$PREV" never || echo "ROLLBACK ALSO FAILED, check the server manually!"
  else
    echo "No previous image to roll back to."
  fi
  exit 1
fi
