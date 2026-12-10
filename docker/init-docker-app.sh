#!/usr/bin/env bash
# =====================================================================
# Prepare a folder for a Docker-deployed app (run as your deploy user).
#
# Usage:  bash docker/init-docker-app.sh <app_name>
# Result: ~/apps/<app_name>/  with an empty .env (chmod 600)
#
# The compose file is copied there by the GitHub Actions workflow on
# every deploy, so it is versioned in your app repo.
# =====================================================================
set -eo pipefail

NAME="$1"
if [ -z "$NAME" ] || [ "$EUID" -eq 0 ]; then
  echo "Usage (as the deploy user, NOT root): bash $0 <app_name>"
  exit 1
fi
if ! [[ "$NAME" =~ ^[a-zA-Z0-9_-]+$ ]]; then
  echo "app_name may only contain letters, digits, - and _"
  exit 1
fi
if ! docker info >/dev/null 2>&1; then
  echo "Cannot talk to Docker. Is it installed, and did you log out/in after setup-docker.sh?"
  exit 1
fi

DIR="$HOME/apps/$NAME"
mkdir -p "$DIR"
if [ ! -f "$DIR/.env" ]; then
  install -m 600 /dev/null "$DIR/.env"
  cat > "$DIR/.env" <<EOF
NODE_ENV=production
PORT=3000
# DATABASE_URL=postgresql://user:pass@127.0.0.1:5432/db
# REDIS_URL=redis://:PASSWORD@127.0.0.1:6379
EOF
fi

cat <<EOF
Created $DIR
 1) Edit the runtime secrets:  nano $DIR/.env
 2) GitHub repo -> Settings -> Secrets and variables -> Actions, add:
      SERVER_HOST      server IP
      SERVER_USER      $USER
      SSH_PRIVATE_KEY  private key whose public key is in ~/.ssh/authorized_keys
 3) In templates/deploy-docker.yml set APP_DIR: apps/$NAME and HEALTH_URL.
 4) Push to main. First deploy pulls the image and starts the container.
EOF
