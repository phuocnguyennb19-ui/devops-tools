#!/usr/bin/env bash
# One role and one database per backend service, role name = database name.
#   secrets   create the files in secrets/ that are missing (never overwrites an existing one)
#   apply     create the missing roles and databases and set each role's password from its secret file;
#             safe to rerun (run it again after rotating a secret file)
# New service: add its name to APPS here and its secret (<name>_db_password) in both places in compose.yml.
set -euo pipefail
cd "$(dirname "$0")/.."

APPS=(orders users)

secrets() {
  mkdir -p secrets
  chmod 700 secrets
  local name file
  for name in postgres_superuser_password "${APPS[@]/%/_db_password}"; do
    file="secrets/${name}"
    if [ -s "$file" ]; then
      echo "kept existing ${file}"
      continue
    fi
    (umask 077 && openssl rand -base64 48 | tr -dc 'A-Za-z0-9' | head -c 32 > "$file")
    # Read by uid 70 in the container; the 0700 directory keeps other host users out.
    chmod 0444 "$file"
    echo "created ${file}"
  done
}

# SQL for psql. The passwords are read by psql inside the container (\set with backticks): they never appear on a
# command line. One variable per role, so a failed read can never reuse another role's password.
provision_sql() {
  local app
  # The statements hold password verifiers: keep them out of the server log if one fails or runs slowly.
  echo "SET log_min_error_statement = panic;"
  echo "SET log_min_duration_statement = -1;"
  for app in "${APPS[@]}"; do
    cat <<SQL
\\set pw_${app} \`cat /run/secrets/${app}_db_password\`
SELECT 'CREATE ROLE "${app}" LOGIN' WHERE NOT EXISTS (SELECT FROM pg_roles WHERE rolname = '${app}') \\gexec
ALTER ROLE "${app}" PASSWORD :'pw_${app}';
SELECT 'CREATE DATABASE "${app}" OWNER "${app}"' WHERE NOT EXISTS (SELECT FROM pg_database WHERE datname = '${app}') \\gexec
REVOKE ALL ON DATABASE "${app}" FROM PUBLIC;
SQL
  done
  echo "REVOKE ALL ON DATABASE postgres FROM PUBLIC;"
}

apply() {
  local app
  for app in "${APPS[@]}"; do
    [[ "$app" =~ ^[a-z][a-z0-9_]*$ ]] || { echo "invalid service name '${app}'" >&2; exit 1; }
    # Checked in the container: an unmounted secret would otherwise become an empty password.
    docker compose exec -T postgres-app test -s "/run/secrets/${app}_db_password" < /dev/null \
      || { echo "/run/secrets/${app}_db_password missing in the container: run $0 secrets, then docker compose up -d --wait" >&2; exit 1; }
  done
  # Superuser over the local socket (SCRAM, so the password comes from the secret).
  # shellcheck disable=SC2016 # expanded inside the container
  provision_sql | docker compose exec -T postgres-app sh -c \
    'PGPASSWORD="$(cat /run/secrets/postgres_superuser_password)" exec psql -X -v ON_ERROR_STOP=1 -q -U "$POSTGRES_USER" -d postgres'
  echo "roles and databases are in place: ${APPS[*]}"
}

case "${1:-}" in
  secrets | apply) "$1" ;;
  *)
    echo "usage: $0 secrets|apply" >&2
    exit 2
    ;;
esac
