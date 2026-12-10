#!/usr/bin/env bash
# =====================================================================
# Install Docker Engine + Compose plugin (official Docker apt repo)
# Target: Ubuntu 22.04 / 24.04. Safe to re-run.
#
# Run:  sudo bash docker/setup-docker.sh
#
# What it does:
#   - installs docker-ce, buildx, compose plugin
#   - log rotation (json-file 10MB x 3) + live-restore in /etc/docker/daemon.json
#   - adds the sudo user to the "docker" group (needed for CI/CD deploys)
#   - installs the deploy helper as /usr/local/bin/docker-deploy
#   - weekly cron to prune old unused images
#
# SECURITY NOTE: Docker-published ports BYPASS ufw. Always publish as
#   "127.0.0.1:PORT:PORT" (or use network_mode: host) and let Nginx do the
#   public side. The templates in this repo already do this.
# =====================================================================
set -eo pipefail

log()  { echo -e "\n\033[1;32m==> $*\033[0m"; }
warn() { echo -e "\033[1;33m[warn] $*\033[0m"; }

if [ "$EUID" -ne 0 ]; then
  echo "Please run as root: sudo bash $0"
  exit 1
fi

SCRIPT_DIR=$(cd "$(dirname "$0")" && pwd)
TARGET_USER="${SUDO_USER:-root}"
export DEBIAN_FRONTEND=noninteractive

# ---------- 1. Docker apt repo ----------
log "Adding Docker apt repository"
apt-get update -y
apt-get install -y ca-certificates curl gnupg
install -m 0755 -d /etc/apt/keyrings
curl -fsSL https://download.docker.com/linux/ubuntu/gpg -o /etc/apt/keyrings/docker.asc
chmod a+r /etc/apt/keyrings/docker.asc

CODENAME=$(. /etc/os-release && echo "${UBUNTU_CODENAME:-$VERSION_CODENAME}")
echo "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/docker.asc] https://download.docker.com/linux/ubuntu ${CODENAME} stable" \
  > /etc/apt/sources.list.d/docker.list

# ---------- 2. Install ----------
log "Installing Docker Engine"
apt-get update -y
apt-get install -y docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin

# ---------- 3. Daemon config ----------
if [ -f /etc/docker/daemon.json ]; then
  warn "/etc/docker/daemon.json already exists, leaving it untouched (add log rotation yourself if missing)"
else
  log "Writing /etc/docker/daemon.json (log rotation, live-restore)"
  cat > /etc/docker/daemon.json <<'EOF'
{
  "log-driver": "json-file",
  "log-opts": { "max-size": "10m", "max-file": "3" },
  "live-restore": true
}
EOF
fi
systemctl enable docker
systemctl restart docker

# ---------- 4. Docker group ----------
if [ "$TARGET_USER" != "root" ]; then
  log "Adding $TARGET_USER to the docker group"
  usermod -aG docker "$TARGET_USER"
  warn "docker group == root-equivalent access. Only give it to your deploy user."
fi

# ---------- 5. Deploy helper ----------
if [ -f "$SCRIPT_DIR/docker-deploy.sh" ]; then
  install -m 755 "$SCRIPT_DIR/docker-deploy.sh" /usr/local/bin/docker-deploy
  echo "Installed /usr/local/bin/docker-deploy"
else
  warn "docker-deploy.sh not found next to this script, skipping helper install"
fi

# ---------- 6. Weekly image prune ----------
cat > /etc/cron.weekly/docker-prune <<'EOF'
#!/bin/sh
# remove unused images older than 14 days (running + recent rollback images are kept)
docker image prune -af --filter "until=336h" >/dev/null 2>&1
docker builder prune -af --filter "until=336h" >/dev/null 2>&1
exit 0
EOF
chmod 755 /etc/cron.weekly/docker-prune

# ---------- 7. Summary ----------
log "DONE"
docker --version
docker compose version
systemctl is-active docker

cat <<EOF

NEXT STEPS:
 1) Log out and back in (so the docker group applies to "$TARGET_USER"), then test:
      docker run --rm hello-world
 2) Create an app folder:   bash docker/init-docker-app.sh myapp
 3) Copy templates/Dockerfile, docker-compose.yml, .dockerignore and
    templates/deploy-docker.yml into your APP repo.
 4) Public access: sudo bash add-site.sh example.com 3000 --www
 5) Containers reach host PostgreSQL/Redis/MySQL via network_mode: host
    (the DBs only listen on 127.0.0.1, see templates/docker-compose.yml).
EOF
