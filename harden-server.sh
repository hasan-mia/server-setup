#!/usr/bin/env bash
# =====================================================================
# Server hardening
#   - SSH: key-only login, root login disabled
#   - fail2ban (blocks brute-force attempts)
#   - Automatic security updates
#   - pm2 log rotation
#   - MySQL cleanup + Redis password
#
# Run from your NON-root sudo user (the one that has your SSH key):
#   sudo bash harden-server.sh
# =====================================================================
set -eo pipefail

log()  { echo -e "\n\033[1;32m==> $*\033[0m"; }
warn() { echo -e "\033[1;33m[warn] $*\033[0m"; }

if [ "$EUID" -ne 0 ]; then
  echo "Please run with sudo: sudo bash $0"
  exit 1
fi

TARGET_USER="${SUDO_USER:-root}"
TARGET_HOME=$(getent passwd "$TARGET_USER" | cut -d: -f6)
CRED_FILE=/root/.server-credentials
export DEBIAN_FRONTEND=noninteractive
cd /tmp

# ---------- 0. Lock-out protection ----------
if [ "$TARGET_USER" = "root" ]; then
  echo "Run this via sudo from a NON-root user (e.g. 'deploy'), not as root directly."
  echo "Otherwise disabling root SSH login would lock you out."
  exit 1
fi
if [ ! -s "$TARGET_HOME/.ssh/authorized_keys" ]; then
  echo "User '$TARGET_USER' has no SSH key in $TARGET_HOME/.ssh/authorized_keys."
  echo "Add your public key first, otherwise you would be locked out. Aborting."
  exit 1
fi

echo "SSH will become KEY-ONLY and root login will be disabled."
echo "Open a SECOND terminal now and confirm you can log in as '$TARGET_USER' with your SSH key."
read -rp "Confirmed? Continue [y/N]: " ans
if [ "$ans" != "y" ] && [ "$ans" != "Y" ]; then
  echo "Aborted."
  exit 1
fi

# ---------- 1. SSH hardening ----------
log "Hardening SSH"
grep -q '^Include /etc/ssh/sshd_config.d/' /etc/ssh/sshd_config \
  || sed -i '1i Include /etc/ssh/sshd_config.d/*.conf' /etc/ssh/sshd_config

# "00-" so it is read before cloud-init files (first value wins in sshd)
cat > /etc/ssh/sshd_config.d/00-hardening.conf <<EOF
PermitRootLogin no
PasswordAuthentication no
KbdInteractiveAuthentication no
PubkeyAuthentication yes
MaxAuthTries 3
LoginGraceTime 30
X11Forwarding no
EOF
sshd -t
systemctl reload ssh 2>/dev/null || systemctl reload sshd
sshd -T | grep -E '^(permitrootlogin|passwordauthentication) '

# ---------- 2. fail2ban ----------
log "Installing fail2ban"
apt-get install -y fail2ban
cat > /etc/fail2ban/jail.local <<EOF
[DEFAULT]
bantime  = 1h
findtime = 10m
maxretry = 5
backend  = systemd

[sshd]
enabled = true
EOF
systemctl enable fail2ban
systemctl restart fail2ban

# ---------- 3. Automatic security updates ----------
log "Enabling unattended security upgrades"
apt-get install -y unattended-upgrades
cat > /etc/apt/apt.conf.d/20auto-upgrades <<EOF
APT::Periodic::Update-Package-Lists "1";
APT::Periodic::Unattended-Upgrade "1";
APT::Periodic::AutocleanInterval "7";
EOF

# ---------- 4. pm2 log rotation ----------
log "Setting up pm2-logrotate for $TARGET_USER"
if [ -s "$TARGET_HOME/.nvm/nvm.sh" ]; then
  sudo -u "$TARGET_USER" -H bash <<EOF
set -eo pipefail
export NVM_DIR="$TARGET_HOME/.nvm"
. "\$NVM_DIR/nvm.sh"
pm2 install pm2-logrotate
pm2 set pm2-logrotate:max_size 10M
pm2 set pm2-logrotate:retain 14
pm2 set pm2-logrotate:compress true
pm2 set pm2-logrotate:rotateInterval '0 0 * * *'
pm2 save
EOF
else
  warn "nvm not found for $TARGET_USER, skipping pm2-logrotate (run setup-server.sh first)"
fi

# ---------- 5. MySQL cleanup ----------
if systemctl is-active --quiet mysql; then
  log "Cleaning up MySQL defaults"
  mysql <<'SQL'
DELETE FROM mysql.user WHERE User='';
DELETE FROM mysql.user WHERE User='root' AND Host NOT IN ('localhost','127.0.0.1','::1');
DROP DATABASE IF EXISTS test;
FLUSH PRIVILEGES;
SQL
fi

# ---------- 6. Redis password ----------
if systemctl cat redis-server >/dev/null 2>&1; then
  log "Setting Redis password"
  touch "$CRED_FILE"
  chmod 600 "$CRED_FILE"
  if ! grep -q '^REDIS_PASSWORD=' "$CRED_FILE"; then
    REDIS_PASSWORD=$(openssl rand -base64 32 | tr -d '/+=' | cut -c1-32)
    echo "REDIS_PASSWORD=$REDIS_PASSWORD" >> "$CRED_FILE"
  else
    REDIS_PASSWORD=$(grep '^REDIS_PASSWORD=' "$CRED_FILE" | cut -d= -f2-)
  fi
  sed -i '/^#\? *requirepass /d' /etc/redis/redis.conf
  echo "requirepass $REDIS_PASSWORD" >> /etc/redis/redis.conf
  systemctl restart redis-server
  REDISCLI_AUTH="$REDIS_PASSWORD" redis-cli ping
fi

# ---------- Summary ----------
log "Hardening done"
cat <<EOF

IMPORTANT:
 1) In your second terminal, confirm SSH key login still works.
    (Your current session stays open, so you can fix things if needed.)
 2) Redis password is saved in: $CRED_FILE  (root only)
      sudo cat $CRED_FILE
    Update your apps' REDIS_URL, e.g.  redis://:PASSWORD@127.0.0.1:6379
    Apps that connect without the password will now fail.
 3) fail2ban status:   sudo fail2ban-client status sshd
EOF
