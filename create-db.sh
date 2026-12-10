#!/usr/bin/env bash
# =====================================================================
# Create a database + a limited-permission user (random strong password)
#
# Usage:  sudo bash create-db.sh <pg|mysql> <dbname> <username>
# Example: sudo bash create-db.sh pg myapp myapp_user
#
# The password is shown ONCE at the end. Save it in your app's .env.
# =====================================================================
set -eo pipefail

TYPE="$1"
DB="$2"
DBUSER="$3"
cd /tmp

if [ "$EUID" -ne 0 ] || [ -z "$TYPE" ] || [ -z "$DB" ] || [ -z "$DBUSER" ]; then
  echo "Usage: sudo bash $0 <pg|mysql> <dbname> <username>"
  exit 1
fi

NAME_RE='^[a-zA-Z_][a-zA-Z0-9_]{0,40}$'
if ! [[ "$DB" =~ $NAME_RE ]] || ! [[ "$DBUSER" =~ $NAME_RE ]]; then
  echo "dbname/username may only contain letters, digits and underscore (max 41 chars)."
  exit 1
fi

PASS=$(openssl rand -base64 32 | tr -d '/+=' | cut -c1-28)

case "$TYPE" in
  pg|postgres|postgresql)
    sudo -u postgres psql -v ON_ERROR_STOP=1 <<SQL
CREATE USER "$DBUSER" WITH PASSWORD '$PASS';
CREATE DATABASE "$DB" OWNER "$DBUSER";
SQL
    URL="postgresql://$DBUSER:$PASS@127.0.0.1:5432/$DB"
    ;;
  mysql)
    mysql <<SQL
CREATE DATABASE \`$DB\` CHARACTER SET utf8mb4 COLLATE utf8mb4_unicode_ci;
CREATE USER '$DBUSER'@'localhost' IDENTIFIED BY '$PASS';
GRANT ALL PRIVILEGES ON \`$DB\`.* TO '$DBUSER'@'localhost';
FLUSH PRIVILEGES;
SQL
    URL="mysql://$DBUSER:$PASS@127.0.0.1:3306/$DB"
    ;;
  *)
    echo "Type must be 'pg' or 'mysql'"
    exit 1
    ;;
esac

cat <<EOF

Created ($TYPE):
  database : $DB
  user     : $DBUSER
  password : $PASS

Connection URL (put in your app's .env, never in git):
  DATABASE_URL=$URL

This password is NOT stored anywhere. Save it now.
EOF
