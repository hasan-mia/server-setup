#!/usr/bin/env bash
# =====================================================================
# OPTIONAL: WireGuard VPN + VPN-only /admin. Run only on servers that need it.
#
# Usage:
#   sudo bash setup-wireguard.sh install                  set up the VPN server
#   sudo bash setup-wireguard.sh add <name> <public_key>  add an admin PC
#   sudo bash setup-wireguard.sh remove <name>            revoke an admin PC
#   sudo bash setup-wireguard.sh list                     show admins
#   sudo bash setup-wireguard.sh lock <domain> [port]     /admin + /api/admin: VPN only
#   sudo bash setup-wireguard.sh unlock <domain>          undo lock
#
# Run "lock" after add-site.sh. Re-running add-site.sh rewrites the site, so lock again.
# Env overrides: WG_PORT=51820  SERVER_IP=x.x.x.x
# =====================================================================
set -euo pipefail

WG_PORT="${WG_PORT:-51820}"
NET="10.8.0"
CONF=/etc/wireguard/wg0.conf
NAME_RE='^[a-zA-Z0-9_-]{1,32}$'
KEY_RE='^[A-Za-z0-9+/]{43}=$'
DOMAIN_RE='^[A-Za-z0-9.-]+$'

die()  { echo "Error: $*" >&2; exit 1; }
usage() { sed -n '2,17p' "$0" | sed 's/^# \{0,1\}//'; exit 1; }
need_wg() { [ -f "$CONF" ] || die "run 'install' first"; }
reload_wg() { wg syncconf wg0 <(wg-quick strip wg0); }

[ "$EUID" -eq 0 ] || die "run with sudo"

case "${1:-}" in
  install)
    if [ -f "$CONF" ]; then
      echo "$CONF already exists, leaving it untouched."
    else
      command -v wg >/dev/null || { apt-get update -y; apt-get install -y wireguard; }
      umask 077
      mkdir -p /etc/wireguard
      cat > "$CONF" <<CFG
[Interface]
Address = ${NET}.1/24
ListenPort = ${WG_PORT}
PrivateKey = $(wg genkey)
CFG
    fi
    if command -v ufw >/dev/null; then ufw allow "${WG_PORT}/udp"; fi
    systemctl enable --now wg-quick@wg0
    echo "Server public key: $(sed -n 's/^PrivateKey = //p' "$CONF" | wg pubkey)"
    ;;

  add)
    need_wg
    name="${2:-}"; key="${3:-}"
    [[ "$name" =~ $NAME_RE ]] || die "name: letters, digits, - and _ only"
    [[ "$key" =~ $KEY_RE ]] || die "that is not a WireGuard public key"
    if grep -qxF "# BEGIN $name" "$CONF"; then die "'$name' already exists"; fi
    if grep -qxF "PublicKey = $key" "$CONF"; then die "this key is already added"; fi
    ip=""
    for i in $(seq 2 254); do
      grep -qxF "AllowedIPs = ${NET}.$i/32" "$CONF" || { ip="${NET}.$i"; break; }
    done
    [ -n "$ip" ] || die "no free VPN IP"
    printf '# BEGIN %s\n[Peer]\nPublicKey = %s\nAllowedIPs = %s/32\n# END %s\n' \
      "$name" "$key" "$ip" "$name" >> "$CONF"
    reload_wg
    server_ip="${SERVER_IP:-$(ip -4 route get 1.1.1.1 | sed -n 's/.* src \([0-9.]*\).*/\1/p')}"
    cat <<OUT

Added '$name' with VPN IP $ip.
On that PC, keep the PrivateKey line in the tunnel and add below it:

Address = $ip/32

[Peer]
PublicKey = $(sed -n 's/^PrivateKey = //p' "$CONF" | wg pubkey)
Endpoint = $server_ip:$(sed -n 's/^ListenPort = //p' "$CONF")
AllowedIPs = ${NET}.1/32
PersistentKeepalive = 25

And add to that PC's hosts file:   ${NET}.1  your-domain.com
OUT
    ;;

  remove)
    need_wg
    name="${2:-}"
    [[ "$name" =~ $NAME_RE ]] || die "give the admin name"
    grep -qxF "# BEGIN $name" "$CONF" || die "'$name' not found"
    sed -i "/^# BEGIN $name\$/,/^# END $name\$/d" "$CONF"
    reload_wg
    echo "Removed '$name'."
    ;;

  list)
    need_wg
    awk '/^# BEGIN /{n=$3} /^AllowedIPs/ && n {print n"\t"$3; n=""}' "$CONF"
    ;;

  lock|unlock)
    domain="${2:-}"; port="${3:-3000}"
    [[ "$domain" =~ $DOMAIN_RE ]] || die "give the domain"
    [[ "$port" =~ ^[0-9]+$ ]] || die "port must be a number"
    site="/etc/nginx/sites-available/$domain"
    snippet="/etc/nginx/snippets/vpn-admin-$domain.conf"
    [ -f "$site" ] || die "$site not found (run add-site.sh first)"
    backup=$(mktemp); cp "$site" "$backup"
    sed -i "\|include $snippet;|d" "$site"
    if [ "$1" = "lock" ]; then
      need_wg
      mkdir -p /etc/nginx/snippets
      cat > "$snippet" <<NGX
location ~* ^/(api/)?admin(/|\$) {
    allow ${NET}.0/24;
    deny all;

    proxy_pass http://127.0.0.1:${port};
    proxy_http_version 1.1;
    proxy_set_header Host \$host;
    proxy_set_header X-Real-IP \$remote_addr;
    proxy_set_header X-Forwarded-For \$proxy_add_x_forwarded_for;
    proxy_set_header X-Forwarded-Proto \$scheme;
}
NGX
      sed -i "s|^\([[:space:]]*\)server_name .*;.*|&\n\1include $snippet;|" "$site"
      grep -qF "include $snippet;" "$site" || { cp "$backup" "$site"; die "no server_name line in $site"; }
    fi
    if ! nginx -t; then cp "$backup" "$site"; die "nginx test failed, site restored"; fi
    systemctl reload nginx
    rm -f "$backup"
    echo "$1 done for $domain"
    ;;

  *) usage ;;
esac