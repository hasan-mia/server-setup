#!/usr/bin/env bash
# =====================================================================
# Add a new site: Nginx reverse proxy -> Node app, plus free SSL
# Usage:  sudo bash add-site.sh <domain> <app_port> [--www]
# Example: sudo bash add-site.sh example.com 3000 --www
#
# Before running: the domain's A record must already point to this server.
# =====================================================================
set -eo pipefail

DOMAIN="$1"
PORT="$2"
WWW="$3"

if [ "$EUID" -ne 0 ] || [ -z "$DOMAIN" ] || [ -z "$PORT" ]; then
  echo "Usage: sudo bash $0 <domain> <app_port> [--www]"
  exit 1
fi

SERVER_NAMES="$DOMAIN"
CERT_DOMAINS="-d $DOMAIN"
if [ "$WWW" = "--www" ]; then
  SERVER_NAMES="$DOMAIN www.$DOMAIN"
  CERT_DOMAINS="-d $DOMAIN -d www.$DOMAIN"
fi

CONF="/etc/nginx/sites-available/$DOMAIN"

cat > "$CONF" <<EOF
server {
    listen 80;
    listen [::]:80;
    server_name ${SERVER_NAMES};

    client_max_body_size 25M;

    location / {
        proxy_pass http://127.0.0.1:${PORT};
        proxy_http_version 1.1;
        proxy_set_header Upgrade \$http_upgrade;
        proxy_set_header Connection "upgrade";
        proxy_set_header Host \$host;
        proxy_set_header X-Real-IP \$remote_addr;
        proxy_set_header X-Forwarded-For \$proxy_add_x_forwarded_for;
        proxy_set_header X-Forwarded-Proto \$scheme;
        proxy_read_timeout 60s;
    }
}
EOF

ln -sf "$CONF" "/etc/nginx/sites-enabled/$DOMAIN"
nginx -t
systemctl reload nginx
echo "Nginx site created for $DOMAIN -> 127.0.0.1:$PORT"

if [ -z "$CERTBOT_EMAIL" ]; then
  read -rp "Email for SSL certificate (Let's Encrypt notices): " CERTBOT_EMAIL
fi

certbot --nginx $CERT_DOMAINS --non-interactive --agree-tos \
  -m "$CERTBOT_EMAIL" --redirect

echo
echo "Done! https://$DOMAIN is live (once your app is running on port $PORT)."
echo "SSL auto-renew is handled by certbot's systemd timer."
