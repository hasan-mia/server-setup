#!/usr/bin/env bash
# =====================================================================
# Create a database + a user, or grant an EXISTING user access to a database.
#
# Usage:  sudo bash create-db.sh <pg|mysql> <dbname> <username>
# Example: sudo bash create-db.sh pg myapp myapp_user
#
# Safe to re-run, nothing is overwritten:
#   - user missing  -> created with a random strong password (shown ONCE)
#   - user exists   -> kept as is, its password is NOT changed
#   - database missing -> created
#   - database exists  -> kept, the user is granted access to it
#
# One user for many databases:
#   sudo bash create-db.sh mysql shop  me
#   sudo bash create-db.sh mysql blog  me     # same user, second database
#
# Per-project users are safer for production apps (a leaked password then only
# exposes one database).
# =====================================================================
set -eo pipefail

TYPE="$1"
DB="$2"
DBUSER="$3"
cd /tmp || exit 1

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
CREATED_USER=0

case "$TYPE" in
  pg|postgres|postgresql)
    PSQL=(sudo -u postgres psql -v ON_ERROR_STOP=1)
    ROLE_EXISTS=$("${PSQL[@]}" -Atc "SELECT 1 FROM pg_roles WHERE rolname='$DBUSER'")
    DB_EXISTS=$("${PSQL[@]}" -Atc "SELECT 1 FROM pg_database WHERE datname='$DB'")

    if [ -z "$ROLE_EXISTS" ]; then
      "${PSQL[@]}" -c "CREATE USER \"$DBUSER\" WITH PASSWORD '$PASS';"
      CREATED_USER=1
    fi
    if [ -z "$DB_EXISTS" ]; then
      "${PSQL[@]}" -c "CREATE DATABASE \"$DB\" OWNER \"$DBUSER\";"
    else
      "${PSQL[@]}" -c "GRANT ALL PRIVILEGES ON DATABASE \"$DB\" TO \"$DBUSER\";"
      "${PSQL[@]}" -d "$DB" -c "GRANT ALL ON SCHEMA public TO \"$DBUSER\";"
      echo "Note: database '$DB' already existed. '$DBUSER' can connect and create objects,"
      echo "      but existing tables keep their current owner."
    fi
    URL_PASS="$PASS"
    URL="postgresql://$DBUSER:%PASS%@127.0.0.1:5432/$DB"
    ;;
  mysql)
    USER_COUNT=$(mysql -N -B -e "SELECT COUNT(*) FROM mysql.user WHERE User='$DBUSER' AND Host='localhost';")
    mysql <<SQL
CREATE DATABASE IF NOT EXISTS \`$DB\` CHARACTER SET utf8mb4 COLLATE utf8mb4_unicode_ci;
SQL
    if [ "$USER_COUNT" = "0" ]; then
      mysql -e "CREATE USER '$DBUSER'@'localhost' IDENTIFIED BY '$PASS';"
      CREATED_USER=1
    fi
    mysql <<SQL
GRANT ALL PRIVILEGES ON \`$DB\`.* TO '$DBUSER'@'localhost';
FLUSH PRIVILEGES;
SQL
    URL_PASS="$PASS"
    URL="mysql://$DBUSER:%PASS%@127.0.0.1:3306/$DB"
    ;;
  *)
    echo "Type must be 'pg' or 'mysql'"
    exit 1
    ;;
esac

if [ "$CREATED_USER" = "1" ]; then
  PASS_LINE="$PASS"
  PASS_NOTE="This password is NOT stored anywhere. Save it now."
else
  URL_PASS="<existing-password>"
  PASS_LINE="(unchanged, user already existed)"
  PASS_NOTE="To set a new password:
  pg:    sudo -u postgres psql -c \"ALTER USER $DBUSER WITH PASSWORD 'NEW';\"
  mysql: sudo mysql -e \"ALTER USER '$DBUSER'@'localhost' IDENTIFIED BY 'NEW';\""
fi
URL="${URL//%PASS%/$URL_PASS}"

cat <<EOF

Done ($TYPE):
  database : $DB
  user     : $DBUSER  $([ "$CREATED_USER" = "1" ] && echo "(created)" || echo "(already existed, access granted)")
  password : $PASS_LINE

Connection URL (put in your app's .env, never in git):
  DATABASE_URL=$URL

$PASS_NOTE
EOF
