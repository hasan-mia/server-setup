#!/usr/bin/env bash
# =====================================================================
# Backup PostgreSQL + MySQL + Redis (+ nginx config), keep N days,
# optionally copy offsite with rclone.
#
# Usage:
#   sudo bash backup.sh                 run a backup now
#   sudo bash backup.sh install-cron    install daily 03:00 cron job
#
# Optional settings in /etc/server-backup.env, e.g.:
#   RETENTION_DAYS=14
#   RCLONE_REMOTE="b2:my-bucket/server-backups"   # offsite copy (needs rclone)
#   PING_URL="https://hc-ping.com/your-uuid"      # dead-man's-switch (healthchecks.io)
#
# RESTORE:
#   PostgreSQL: pg_restore -d <db> <file>.dump        (as postgres user)
#   MySQL:      gunzip < <file>.sql.gz | mysql <db>
#   Redis:      stop redis, replace dump.rdb in /var/lib/redis, start redis
# =====================================================================
set -eo pipefail
umask 077
SCRIPT_PATH=$(readlink -f "$0")
cd /tmp

if [ "$EUID" -ne 0 ]; then
  echo "Run as root: sudo bash $0"
  exit 1
fi

if [ "$1" = "install-cron" ]; then
  install -m 750 "$SCRIPT_PATH" /usr/local/sbin/server-backup
  cat > /etc/cron.d/server-backup <<EOF
PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
0 3 * * * root flock -n /var/lock/server-backup.lock /usr/local/sbin/server-backup >> /var/log/server-backup.log 2>&1
EOF
  chmod 644 /etc/cron.d/server-backup
  cat > /etc/logrotate.d/server-backup <<EOF
/var/log/server-backup.log {
    weekly
    rotate 4
    compress
    missingok
    notifempty
}
EOF
  echo "Installed: daily backup at 03:00 (server time)."
  echo "Log: /var/log/server-backup.log   Backups: /var/backups/server"
  exit 0
fi

BACKUP_ROOT="${BACKUP_ROOT:-/var/backups/server}"
RETENTION_DAYS="${RETENTION_DAYS:-14}"
RCLONE_REMOTE="${RCLONE_REMOTE:-}"
PING_URL="${PING_URL:-}"
[ -f /etc/server-backup.env ] && . /etc/server-backup.env
[ -f /root/.server-credentials ] && . /root/.server-credentials

TS=$(date +%Y-%m-%d_%H%M%S)
DEST="$BACKUP_ROOT/$TS"
mkdir -p "$DEST"
chmod 700 "$BACKUP_ROOT" "$DEST"
FAILED=0
echo "[$(date '+%F %T')] Backup started -> $DEST"

# ---------- PostgreSQL ----------
if systemctl is-active --quiet postgresql; then
  mkdir -p "$DEST/postgres"
  DBS=$(sudo -u postgres psql -Atc "SELECT datname FROM pg_database WHERE datistemplate = false AND datname <> 'postgres';")
  for db in $DBS; do
    # shellcheck disable=SC2024
    sudo -u postgres pg_dump -Fc "$db" > "$DEST/postgres/$db.dump" \
      || { echo "  PostgreSQL dump FAILED: $db"; FAILED=1; }
  done
  # shellcheck disable=SC2024
  sudo -u postgres pg_dumpall --globals-only > "$DEST/postgres/_globals.sql" \
    || { echo "  PostgreSQL globals dump FAILED"; FAILED=1; }
  echo "  PostgreSQL done"
fi

# ---------- MySQL ----------
if systemctl is-active --quiet mysql; then
  mkdir -p "$DEST/mysql"
  DBS=$(mysql -Nse "SHOW DATABASES" | grep -Ev '^(information_schema|performance_schema|mysql|sys)$' || true)
  for db in $DBS; do
    mysqldump --single-transaction --routines --triggers --events "$db" | gzip > "$DEST/mysql/$db.sql.gz" \
      || { echo "  MySQL dump FAILED: $db"; FAILED=1; }
  done
  echo "  MySQL done"
fi

# ---------- Redis ----------
if systemctl is-active --quiet redis-server; then
  mkdir -p "$DEST/redis"
  if [ -n "$REDIS_PASSWORD" ]; then export REDISCLI_AUTH="$REDIS_PASSWORD"; fi
  if redis-cli --rdb "$DEST/redis/dump.rdb" >/dev/null 2>&1; then
    gzip "$DEST/redis/dump.rdb"
    echo "  Redis done"
  else
    echo "  Redis snapshot FAILED"; FAILED=1
  fi
fi

# ---------- Config ----------
tar czf "$DEST/nginx-config.tar.gz" -C / etc/nginx 2>/dev/null || true

# ---------- Retention (local) ----------
find "$BACKUP_ROOT" -mindepth 1 -maxdepth 1 -type d -mtime +"$RETENTION_DAYS" -exec rm -rf {} +

# ---------- Offsite ----------
if [ -n "$RCLONE_REMOTE" ]; then
  if command -v rclone >/dev/null 2>&1; then
    rclone copy "$DEST" "$RCLONE_REMOTE/$TS" && echo "  Offsite copy done" \
      || { echo "  Offsite copy FAILED"; FAILED=1; }
    rclone delete "$RCLONE_REMOTE" --min-age "${RETENTION_DAYS}d" --rmdirs || true
  else
    echo "  RCLONE_REMOTE is set but rclone is not installed (sudo apt install rclone)"
    FAILED=1
  fi
fi

echo "[$(date '+%F %T')] Backup finished, size: $(du -sh "$DEST" | cut -f1), failed=$FAILED"

if [ "$FAILED" -eq 0 ]; then
  [ -n "$PING_URL" ] && curl -fsS -m 10 "$PING_URL" >/dev/null || true
  exit 0
else
  [ -n "$PING_URL" ] && curl -fsS -m 10 "$PING_URL/fail" >/dev/null || true
  exit 1
fi
