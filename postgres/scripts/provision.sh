#!/usr/bin/env bash
# Roles and databases of every stack in devops-stacks/ that uses this shared PostgreSQL.
#   secrets   create the files in secrets/ that are missing (never overwrites an existing one)
#   apply     create the missing roles and databases and set each role's password from its secret file;
#             safe to rerun (run it again after rotating a secret file)
# Client stacks mount the same files (../postgres/secrets/<name>), so each password has one source.
set -euo pipefail
cd "$(dirname "$0")/.."

SECRETS=(postgres_superuser_password kong_pg_password peerdb_catalog_password temporal_db_password
  postgres_exporter_password keycloak_db_password metabase_db_password)

secrets() {
  mkdir -p secrets
  chmod 700 secrets
  local name file
  for name in "${SECRETS[@]}"; do
    file="secrets/${name}"
    if [ -s "$file" ]; then
      echo "kept existing ${file}"
      continue
    fi
    (umask 077 && openssl rand -base64 48 | tr -dc 'A-Za-z0-9' | head -c 32 > "$file")
    # Bind-mounted into containers that run as different uids (postgres 70, kong 1001, keycloak 1000,
    # metabase 2000, exporter 65534):
    # readable by all on the host, protected by the 0700 directory.
    chmod 0444 "$file"
    echo "created ${file}"
  done
}

apply() {
  local name
  for name in "${SECRETS[@]}"; do
    [ -s "secrets/${name}" ] || { echo "secrets/${name} missing: run $0 secrets" >&2; exit 1; }
  done
  # Superuser over the local socket (SCRAM, so the password comes from the secret). The application
  # passwords are read by psql (\set with backticks): they never appear on a command line.
  docker compose exec -T postgres sh -c \
    'PGPASSWORD="$(cat /run/secrets/postgres_superuser_password)" exec psql -v ON_ERROR_STOP=1 -q -U "$POSTGRES_USER" -d postgres' <<'SQL'
\set kong_pw `cat /run/secrets/kong_pg_password`
\set peerdb_pw `cat /run/secrets/peerdb_catalog_password`
\set temporal_pw `cat /run/secrets/temporal_db_password`
\set exporter_pw `cat /run/secrets/postgres_exporter_password`
\set keycloak_pw `cat /run/secrets/keycloak_db_password`
\set metabase_pw `cat /run/secrets/metabase_db_password`

SELECT format('CREATE ROLE %I LOGIN', r) FROM unnest(ARRAY['kong', 'peerdb', 'temporal', 'postgres_exporter', 'keycloak', 'metabase']) AS r
 WHERE NOT EXISTS (SELECT FROM pg_roles WHERE rolname = r) \gexec
ALTER ROLE kong PASSWORD :'kong_pw';
ALTER ROLE peerdb PASSWORD :'peerdb_pw';
ALTER ROLE temporal PASSWORD :'temporal_pw';
ALTER ROLE postgres_exporter PASSWORD :'exporter_pw';
ALTER ROLE keycloak PASSWORD :'keycloak_pw';
ALTER ROLE metabase PASSWORD :'metabase_pw';

-- One database per application, owned by its role.
SELECT format('CREATE DATABASE %I OWNER %I', d, o)
  FROM (VALUES ('kong', 'kong'), ('peerdb', 'peerdb'), ('temporal', 'temporal'), ('temporal_visibility', 'temporal'),
               ('keycloak', 'keycloak'), ('metabase', 'metabase')) AS t(d, o)
 WHERE NOT EXISTS (SELECT FROM pg_database WHERE datname = d) \gexec

-- Every database is reachable only by its owner and the superuser; the exporter reads server-wide
-- statistics through pg_monitor from the postgres database.
REVOKE ALL ON DATABASE postgres, kong, peerdb, temporal, temporal_visibility, keycloak, metabase FROM PUBLIC;
GRANT CONNECT ON DATABASE postgres TO postgres_exporter;
GRANT pg_monitor TO postgres_exporter;

-- Temporal's visibility schema needs btree_gin.
\c temporal_visibility
CREATE EXTENSION IF NOT EXISTS btree_gin;
SQL
  echo "roles and databases are in place: kong, peerdb, temporal (+ temporal_visibility), keycloak, metabase, postgres_exporter"
}

case "${1:-}" in
  secrets | apply) "$1" ;;
  *)
    echo "usage: $0 secrets|apply" >&2
    exit 2
    ;;
esac
