#!/usr/bin/env bash
# =====================================================================
# Modular server setup: install only the components you need.
# Target: Ubuntu 22.04 / 24.04 (any VPS). Safe to re-run.
#
# Usage:
#   sudo bash setup-server.sh                      interactive menu (asks per component)
#   sudo bash setup-server.sh --all                everything, no questions
#   sudo bash setup-server.sh --only node,nginx    just these
#   sudo bash setup-server.sh --skip mysql,redis   everything except these
#   sudo bash setup-server.sh --list               show components and exit
#
# Components:
#   swap       swapfile + low swappiness (safety net on small VPS)
#   node       nvm + Node LTS + pnpm + pm2 (+ pm2 start on boot)   <- for pm2 apps
#   postgres   PostgreSQL (localhost only, tuned to your RAM)
#   redis      Redis (localhost only, AOF, noeviction)
#   mysql      MySQL (localhost only, tuned to your RAM)
#   nginx      Nginx + Certbot (SSL)
#   firewall   UFW: allow SSH, 80, 443 only
#
# Docker is separate:  sudo bash docker/setup-docker.sh
#
# Tuning is derived from total RAM. Override with env vars, e.g.:
#   sudo PG_SHARED_BUFFERS=2GB SWAP_SIZE=4G bash setup-server.sh --all
# =====================================================================
set -eo pipefail

ALL_COMPONENTS="swap node postgres redis mysql nginx firewall"
NVM_VERSION="${NVM_VERSION:-v0.40.3}"
SWAP_SIZE="${SWAP_SIZE-2G}"                      # "" to skip swap creation

MEM_MB=$(awk '/^MemTotal:/ {printf "%d", $2/1024}' /proc/meminfo)
PG_SHARED_BUFFERS="${PG_SHARED_BUFFERS:-$((MEM_MB / 8))MB}"
PG_EFFECTIVE_CACHE="${PG_EFFECTIVE_CACHE:-$((MEM_MB * 3 / 8))MB}"
MYSQL_BUFFER_POOL="${MYSQL_BUFFER_POOL:-$((MEM_MB / 8))M}"
REDIS_MAXMEMORY="${REDIS_MAXMEMORY:-$((MEM_MB / 8))mb}"

log()  { echo -e "\n\033[1;32m==> $*\033[0m"; }
warn() { echo -e "\033[1;33m[warn] $*\033[0m"; }

usage() { sed -n '2,26p' "$0" | sed 's/^# \{0,1\}//'; }

# ---------- argument parsing ----------
SELECTED=""
valid() { [[ " $ALL_COMPONENTS " == *" $1 "* ]]; }
csv_check() {
  for c in ${1//,/ }; do
    valid "$c" || { echo "Unknown component: $c (valid: $ALL_COMPONENTS)"; exit 1; }
  done
}

case "$1" in
  -h|--help) usage; exit 0 ;;
  --list)    echo "Components: $ALL_COMPONENTS"; exit 0 ;;
  --all)     SELECTED="$ALL_COMPONENTS" ;;
  --only)    [ -n "$2" ] || { usage; exit 1; }; csv_check "$2"; SELECTED="${2//,/ }" ;;
  --skip)    [ -n "$2" ] || { usage; exit 1; }; csv_check "$2"
             for c in $ALL_COMPONENTS; do [[ ",$2," == *",$c,"* ]] || SELECTED+="$c "; done ;;
  "")        ;;   # interactive below
  *)         usage; exit 1 ;;
esac

if [ "$EUID" -ne 0 ]; then
  echo "Please run as root: sudo bash $0 ..."
  exit 1
fi

if [ -z "$SELECTED" ]; then
  if [ -t 0 ]; then
    echo "Choose what to install on this server (Enter = yes):"
    for c in $ALL_COMPONENTS; do
      read -rp "  install $c? [Y/n] " a
      case "$a" in n|N) ;; *) SELECTED+="$c " ;; esac
    done
  else
    SELECTED="$ALL_COMPONENTS"
  fi
fi
has() { [[ " $SELECTED " == *" $1 "* ]]; }
[ -n "${SELECTED// /}" ] || { echo "Nothing selected, exiting."; exit 0; }
echo "Installing: $SELECTED  (RAM: ${MEM_MB}MB)"

# The user who will own node/pnpm/pm2 (the sudo caller, or root)
TARGET_USER="${SUDO_USER:-root}"
TARGET_HOME=$(getent passwd "$TARGET_USER" | cut -d: -f6)
export DEBIAN_FRONTEND=noninteractive

# ---------- 1. System update + base packages (always) ----------
log "Updating system & installing base packages"
apt-get update -y
apt-get upgrade -y
apt-get install -y curl wget git build-essential ca-certificates gnupg \
  unzip zip htop ufw software-properties-common

# ---------- 2. Swap ----------
if has swap && [ -n "$SWAP_SIZE" ] && ! swapon --show | grep -q '/swapfile'; then
  log "Creating ${SWAP_SIZE} swap"
  fallocate -l "$SWAP_SIZE" /swapfile
  chmod 600 /swapfile
  mkswap /swapfile
  swapon /swapfile
  grep -q '/swapfile' /etc/fstab || echo '/swapfile none swap sw 0 0' >> /etc/fstab
  echo 'vm.swappiness=10' > /etc/sysctl.d/99-swappiness.conf
  sysctl -p /etc/sysctl.d/99-swappiness.conf >/dev/null
fi

# ---------- 3. PostgreSQL ----------
if has postgres; then
  log "Installing PostgreSQL (shared_buffers=${PG_SHARED_BUFFERS})"
  apt-get install -y postgresql postgresql-contrib
  for confdir in /etc/postgresql/*/main/conf.d; do
    [ -d "$confdir" ] || continue
    cat > "$confdir/99-custom.conf" <<EOF
shared_buffers = ${PG_SHARED_BUFFERS}
effective_cache_size = ${PG_EFFECTIVE_CACHE}
work_mem = 16MB
maintenance_work_mem = 256MB
max_connections = 100
EOF
  done
  systemctl enable postgresql
  systemctl restart postgresql
fi

# ---------- 4. Redis ----------
if has redis; then
  log "Installing Redis (maxmemory=${REDIS_MAXMEMORY})"
  apt-get install -y redis-server
  REDIS_CONF=/etc/redis/redis.conf
  sed -i 's/^supervised .*/supervised systemd/' "$REDIS_CONF"
  # queue-safe: never evict keys (BullMQ etc.), and persist to disk (AOF)
  sed -i '/^#\? *maxmemory-policy /d' "$REDIS_CONF"
  echo "maxmemory-policy noeviction" >> "$REDIS_CONF"
  sed -i 's/^appendonly .*/appendonly yes/' "$REDIS_CONF"
  if grep -q '^maxmemory ' "$REDIS_CONF"; then
    sed -i "s/^maxmemory .*/maxmemory ${REDIS_MAXMEMORY}/" "$REDIS_CONF"
  else
    echo "maxmemory ${REDIS_MAXMEMORY}" >> "$REDIS_CONF"
  fi
  # keep Redis local-only
  sed -i 's/^bind .*/bind 127.0.0.1 ::1/' "$REDIS_CONF"
  systemctl enable redis-server
  systemctl restart redis-server
fi

# ---------- 5. MySQL ----------
if has mysql; then
  log "Installing MySQL (innodb_buffer_pool_size=${MYSQL_BUFFER_POOL})"
  apt-get install -y mysql-server
  cat > /etc/mysql/mysql.conf.d/99-custom.cnf <<EOF
[mysqld]
innodb_buffer_pool_size = ${MYSQL_BUFFER_POOL}
max_connections = 100
performance_schema = OFF
bind-address = 127.0.0.1
EOF
  systemctl enable mysql
  systemctl restart mysql
fi

# ---------- 6. NVM + Node (LTS) + pnpm + pm2 (for TARGET_USER) ----------
if has node; then
  log "Installing nvm, Node LTS, pnpm, pm2 for user: $TARGET_USER"
  sudo -u "$TARGET_USER" -H bash <<EOF
set -eo pipefail
export HOME="$TARGET_HOME"
export NVM_DIR="\$HOME/.nvm"

if [ ! -s "\$NVM_DIR/nvm.sh" ]; then
  curl -fsSL https://raw.githubusercontent.com/nvm-sh/nvm/${NVM_VERSION}/install.sh | bash
fi

. "\$NVM_DIR/nvm.sh"
nvm install --lts
nvm alias default 'lts/*'
nvm use default

npm install -g pnpm pm2
pnpm setup || true

echo "node:  \$(node -v)"
echo "npm:   \$(npm -v)"
echo "pnpm:  \$(pnpm -v)"
echo "pm2:   \$(pm2 -v)"
EOF

  # pm2 auto-start on reboot (systemd)
  log "Configuring pm2 startup on boot"
  NODE_BIN_DIR=$(sudo -u "$TARGET_USER" -H bash -c ". $TARGET_HOME/.nvm/nvm.sh >/dev/null 2>&1; dirname \$(nvm which default)")
  env PATH="$PATH:$NODE_BIN_DIR" "$NODE_BIN_DIR/pm2" startup systemd -u "$TARGET_USER" --hp "$TARGET_HOME" \
    || warn "pm2 startup failed, run it manually later"
fi

# ---------- 7. Nginx + Certbot (SSL) ----------
if has nginx; then
  log "Installing Nginx & Certbot"
  apt-get install -y nginx certbot python3-certbot-nginx
  rm -f /etc/nginx/sites-enabled/default
  systemctl enable nginx
  nginx -t && systemctl restart nginx
fi

# ---------- 8. Firewall ----------
if has firewall; then
  log "Configuring UFW firewall (SSH, 80, 443 only)"
  ufw allow OpenSSH
  ufw allow 80/tcp
  ufw allow 443/tcp
  ufw --force enable
fi

# ---------- 9. Summary ----------
log "DONE! Service status:"
for s in postgresql redis-server mysql nginx; do
  systemctl cat "$s" >/dev/null 2>&1 || continue
  printf "%-15s %s\n" "$s" "$(systemctl is-active $s)"
done

cat <<'EOF'

----------------------------------------------------------------
NEXT STEPS (manual, important):

1) Reload shell so nvm/pnpm work (if you installed "node"):
     source ~/.bashrc

2) Git identity:
     git config --global user.name  "Your Name"
     git config --global user.email "you@example.com"

3) Databases: create a DB + limited user with a random password:
     sudo bash create-db.sh pg myapp myapp_user      # or: mysql

4) MySQL only: sudo mysql_secure_installation (or run harden-server.sh)

5) Redis password: sudo bash harden-server.sh sets one for you.

6) After your first `pm2 start`, run: pm2 save

All DBs listen on localhost only. Do NOT open 5432/3306/6379
in the firewall; use an SSH tunnel if you need remote access.
----------------------------------------------------------------
EOF
