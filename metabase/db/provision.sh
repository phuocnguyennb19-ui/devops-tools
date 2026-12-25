#!/bin/sh
# Roles and databases of this stack in its own PostgreSQL (compose.db.yml). Runs by itself when the data volume is
# empty. Safe to rerun, e.g. after rotating a password file and recreating the containers:
#   docker compose exec <tool>-db /docker-entrypoint-initdb.d/provision.sh
# From compose.db.yml: DB_ROLES="role:secret_file ...", DB_DATABASES="database:owner ...", DB_EXTENSIONS="database:ext ..."
set -eu

PGPASSWORD=$(cat /run/secrets/postgres_superuser_password)
export PGPASSWORD

sql() { psql -X -q -v ON_ERROR_STOP=1 -U "$POSTGRES_USER" -d "$1"; }
valid() {
  case "$1" in '' | *[!a-z0-9_]*) echo "provision: invalid name '$1'" >&2; exit 1 ;; esac
}

for item in $DB_ROLES; do
  role=${item%%:*} secret=${item#*:}
  valid "$role"; valid "$secret"
  [ -s "/run/secrets/$secret" ] || { echo "provision: /run/secrets/$secret is missing or empty" >&2; exit 1; }
  # psql reads the password itself (\set with backticks): it is never on a command line, nor in the server log.
  sql postgres <<SQL
SET log_min_error_statement = panic;
SET log_min_duration_statement = -1;
\set pw \`cat /run/secrets/$secret\`
SELECT 'CREATE ROLE "$role" LOGIN' WHERE NOT EXISTS (SELECT FROM pg_roles WHERE rolname = '$role') \gexec
ALTER ROLE "$role" PASSWORD :'pw';
SQL
done

for item in $DB_DATABASES; do
  db=${item%%:*} owner=${item#*:}
  valid "$db"; valid "$owner"
  sql postgres <<SQL
SELECT 'CREATE DATABASE "$db" OWNER "$owner"' WHERE NOT EXISTS (SELECT FROM pg_database WHERE datname = '$db') \gexec
REVOKE ALL ON DATABASE "$db" FROM PUBLIC;
SQL
done

for item in ${DB_EXTENSIONS:-}; do
  db=${item%%:*} ext=${item#*:}
  valid "$db"; valid "$ext"
  echo "CREATE EXTENSION IF NOT EXISTS \"$ext\";" | sql "$db"
done
# postgres_exporter (../monitor) reads server-wide statistics from the postgres database, nothing else.
sql postgres <<'SQL'
REVOKE ALL ON DATABASE postgres FROM PUBLIC;
GRANT CONNECT ON DATABASE postgres TO postgres_exporter;
GRANT pg_monitor TO postgres_exporter;
SQL
echo "provision: roles and databases are in place: $DB_DATABASES"
