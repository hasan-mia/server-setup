#!/usr/bin/env bash
# =====================================================================
# First-time setup of a pm2-deployed app (run as your deploy user, NOT root).
# Creates ~/apps/<name>, a per-app GitHub deploy key, clones the repo,
# creates .env, and does the first build + pm2 start.
#
# Usage:  bash init-app.sh <app_name> <git@github.com:owner/repo.git> [branch]
# Example: bash init-app.sh myapp git@github.com:me/myapp.git main
#
# After this, templates/deploy.yml (GitHub Actions) can deploy on every push.
# Requires setup-server.sh to have been run (nvm, pnpm, pm2).
# =====================================================================
set -eo pipefail

NAME="$1"
REPO="$2"
BRANCH="${3:-main}"

if [ -z "$NAME" ] || [ -z "$REPO" ] || [ "$EUID" -eq 0 ]; then
  echo "Usage (as the deploy user, NOT root): bash $0 <app_name> <git@github.com:owner/repo.git> [branch]"
  exit 1
fi
if ! [[ "$NAME" =~ ^[a-zA-Z0-9_-]+$ ]]; then
  echo "app_name may only contain letters, digits, - and _"
  exit 1
fi
if [[ "$REPO" != git@github.com:* ]]; then
  echo "Repo must be an SSH URL like git@github.com:owner/repo.git"
  exit 1
fi

DIR="$HOME/apps/$NAME"
KEY="$HOME/.ssh/deploy_$NAME"
ALIAS="github-$NAME"

mkdir -p "$HOME/.ssh" "$HOME/apps"
chmod 700 "$HOME/.ssh"

# ---------- per-app deploy key ----------
if [ ! -f "$KEY" ]; then
  ssh-keygen -t ed25519 -N "" -C "deploy-$NAME@$(hostname)" -f "$KEY" >/dev/null
fi
if ! grep -q "^Host $ALIAS\$" "$HOME/.ssh/config" 2>/dev/null; then
  cat >> "$HOME/.ssh/config" <<EOF

Host $ALIAS
  HostName github.com
  User git
  IdentityFile $KEY
  IdentitiesOnly yes
  StrictHostKeyChecking accept-new
EOF
  chmod 600 "$HOME/.ssh/config"
fi

echo
echo "Add this key as a READ-ONLY deploy key:"
echo "  GitHub repo -> Settings -> Deploy keys -> Add deploy key"
echo
cat "$KEY.pub"
echo
read -rp "Added it? Press Enter to clone... " _

# ---------- clone ----------
if [ -d "$DIR/.git" ]; then
  echo "$DIR already cloned, skipping."
else
  git clone --branch "$BRANCH" "${REPO/git@github.com:/git@$ALIAS:}" "$DIR"
fi

# ---------- .env ----------
if [ ! -f "$DIR/.env" ]; then
  install -m 600 /dev/null "$DIR/.env"
  cat > "$DIR/.env" <<EOF
NODE_ENV=production
PORT=3000
# DATABASE_URL=postgresql://user:pass@127.0.0.1:5432/db
# REDIS_URL=redis://:PASSWORD@127.0.0.1:6379
EOF
fi

echo
echo "Fill in the secrets now:  nano $DIR/.env"
read -rp "Done editing .env? Press Enter to build and start (Ctrl+C to skip)... " _

# ---------- first build + start ----------
export NVM_DIR="$HOME/.nvm"
# shellcheck disable=SC1091
. "$NVM_DIR/nvm.sh"
cd "$DIR"
if [ ! -f ecosystem.config.js ]; then
  echo "No ecosystem.config.js in the repo yet. Copy templates/ecosystem.config.js into it, push, then re-run."
  exit 1
fi
pnpm install --frozen-lockfile
pnpm run --if-present build
pm2 start ecosystem.config.js
pm2 save

cat <<EOF

App is running under pm2:  pm2 status
Next:
 1) Public domain:  sudo bash add-site.sh example.com 3000 --www
 2) GitHub secrets: SERVER_HOST, SERVER_USER=$USER, SSH_PRIVATE_KEY
 3) In templates/deploy.yml set APP_DIR: apps/$NAME and PM2_NAME to your app name.
EOF
