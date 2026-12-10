#!/usr/bin/env bash
# =====================================================================
# Lightweight server monitor (runs every 5 minutes from cron).
# Checks: services, disk usage, memory usage, and optional website URLs.
# Alerts only when the problem list CHANGES (no spam), and on recovery.
#
# Usage:
#   sudo bash monitor.sh                run one check now
#   sudo bash monitor.sh install-cron   install 5-minute cron job
#
# Settings go in /etc/server-monitor.env, e.g.:
#   ALERT_WEBHOOK_URL="https://hooks.slack.com/services/XXX"   # Slack or Discord webhook
#   CHECK_URLS="https://example.com https://api.example.com/health"
#   HEARTBEAT_URL="https://hc-ping.com/your-uuid"              # optional dead-man's-switch
#   SERVICES="postgresql mysql redis-server nginx docker"
#   PM2_USER="deploy"                                          # also alert if a pm2 app is not online
#   DISK_LIMIT=85
#   MEM_LIMIT=90
# =====================================================================
set -o pipefail
SCRIPT_PATH=$(readlink -f "$0")
cd /tmp || exit 1

if [ "$EUID" -ne 0 ]; then
  echo "Run as root: sudo bash $0"
  exit 1
fi

if [ "$1" = "install-cron" ]; then
  install -m 750 "$SCRIPT_PATH" /usr/local/sbin/server-monitor
  cat > /etc/cron.d/server-monitor <<EOF
PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
*/5 * * * * root /usr/local/sbin/server-monitor >> /var/log/server-monitor.log 2>&1
EOF
  chmod 644 /etc/cron.d/server-monitor
  cat > /etc/logrotate.d/server-monitor <<EOF
/var/log/server-monitor.log {
    weekly
    rotate 4
    compress
    missingok
    notifempty
}
EOF
  echo "Installed: monitor runs every 5 minutes."
  echo "Configure alerts in /etc/server-monitor.env (see comments at top of this script)."
  exit 0
fi

SERVICES="postgresql mysql redis-server nginx docker"
DISK_LIMIT=85
MEM_LIMIT=90
CHECK_URLS=""
ALERT_WEBHOOK_URL=""
HEARTBEAT_URL=""
PM2_USER=""        # set to your deploy user to also check pm2 apps
[ -f /etc/server-monitor.env ] && . /etc/server-monitor.env

NL=$'\n'
PROBLEMS=""

# --- services ---
for s in $SERVICES; do
  systemctl cat "$s" >/dev/null 2>&1 || continue   # not installed -> skip
  systemctl is-active --quiet "$s" || PROBLEMS+="- service $s is DOWN${NL}"
done

# --- pm2 apps (optional: PM2_USER=deploy in /etc/server-monitor.env) ---
if [ -n "$PM2_USER" ] && id "$PM2_USER" >/dev/null 2>&1; then
  PM2_HOME_DIR=$(getent passwd "$PM2_USER" | cut -d: -f6)
  if [ -s "$PM2_HOME_DIR/.nvm/nvm.sh" ]; then
    BAD=$(sudo -u "$PM2_USER" -H bash -c ". '$PM2_HOME_DIR/.nvm/nvm.sh' >/dev/null 2>&1; pm2 jlist 2>/dev/null" \
      | python3 -c 'import sys,json
d=sys.stdin.read(); d=d[d.find("["):]
try: apps=json.loads(d)
except Exception: print("pm2-unreadable"); sys.exit()
for p in apps:
    if p["pm2_env"]["status"]!="online": print(p["name"])' 2>/dev/null)
    for a in $BAD; do PROBLEMS+="- pm2 app $a is not online${NL}"; done
  fi
fi

# --- docker containers (unhealthy or crash-looping) ---
if command -v docker >/dev/null 2>&1 && systemctl is-active --quiet docker; then
  for c in $(docker ps --filter health=unhealthy --format '{{.Names}}' 2>/dev/null) \
           $(docker ps --filter status=restarting --format '{{.Names}}' 2>/dev/null); do
    PROBLEMS+="- container $c is unhealthy/restarting${NL}"
  done
fi

# --- disk ---
DISK=$(df --output=pcent / | tail -1 | tr -dc '0-9')
[ "${DISK:-0}" -ge "$DISK_LIMIT" ] && PROBLEMS+="- disk usage is ${DISK}% (limit ${DISK_LIMIT}%)${NL}"

# --- memory (used = total - available) ---
MEM=$(free | awk '/^Mem:/ {printf "%d", ($2-$7)/$2*100}')
[ "${MEM:-0}" -ge "$MEM_LIMIT" ] && PROBLEMS+="- memory usage is ${MEM}% (limit ${MEM_LIMIT}%)${NL}"

# --- websites ---
for u in $CHECK_URLS; do
  curl -fsS -o /dev/null --max-time 10 "$u" 2>/dev/null || PROBLEMS+="- URL check failed: $u${NL}"
done

send_alert() {
  [ -z "$ALERT_WEBHOOK_URL" ] && return 0
  local msg="${1//$'\n'/\\n}"
  curl -fsS -m 10 -H 'Content-Type: application/json' \
    -d "{\"text\":\"$msg\",\"content\":\"$msg\"}" "$ALERT_WEBHOOK_URL" >/dev/null || true
}

STATE=/var/tmp/server-monitor.last
LAST=$(cat "$STATE" 2>/dev/null || true)
HOST=$(hostname)

if [ "$PROBLEMS" != "$LAST" ]; then
  if [ -n "$PROBLEMS" ]; then
    echo "[$(date '+%F %T')] PROBLEMS:"
    printf '%s' "$PROBLEMS"
    send_alert "[ALERT] $HOST${NL}${PROBLEMS}"
  else
    echo "[$(date '+%F %T')] Recovered, all checks OK"
    send_alert "[OK] $HOST recovered, all checks passing"
  fi
  printf '%s' "$PROBLEMS" > "$STATE"
fi

[ -n "$HEARTBEAT_URL" ] && curl -fsS -m 10 "$HEARTBEAT_URL" >/dev/null || true
exit 0
