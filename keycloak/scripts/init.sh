#!/usr/bin/env bash
# First-time setup of Keycloak: .env from .env.example and secrets/keycloak_admin_password (temporary admin).
# The database password is ../postgres/secrets/keycloak_db_password, created by the postgres stack.
# Never overwrites an existing file and never prints a secret.
set -euo pipefail
cd "$(dirname "$0")/.."

log() { printf 'init: %s\n' "$*" >&2; }

# --own-db: this stack runs its own PostgreSQL (compose.db.yml) instead of the shared ../postgres.
want_own_db=false
case "${1:-}" in
  "") ;;
  --own-db) want_own_db=true ;;
  *) echo "usage: $0 [--own-db]" >&2; exit 2 ;;
esac
own_db() { grep -qE '^COMPOSE_FILE=.*compose\.db\.yml' .env 2>/dev/null; }
command -v openssl >/dev/null || { log "ERROR: openssl is required"; exit 1; }

if [ -e .env ]; then
  log ".env exists, kept"
  # Keys added to .env.example since this .env was created. Existing values are never changed.
  [ -z "$(tail -c1 .env)" ] || echo >> .env
  while IFS= read -r line; do
    key=${line%%=*}
    grep -q "^${key}=" .env || { printf '%s\n' "$line" >> .env; log "$key added to .env"; }
  done < <(grep -E '^[A-Za-z_][A-Za-z0-9_]*=' .env.example | grep -v '^COMPOSE_PROFILES=')
else
  (umask 077 && cp .env.example .env)
  log ".env created from .env.example: review KC_HOSTNAME and KEYCLOAK_PORT"
fi

if $want_own_db && ! own_db; then
  if grep -q '^COMPOSE_FILE=' .env; then
    log "ERROR: .env already sets COMPOSE_FILE: add compose.db.yml to it by hand, then rerun"
    exit 1
  fi
  printf '\n# Own PostgreSQL (keycloak-db). Remove this line to go back to ../postgres.\nCOMPOSE_FILE=compose.yml:compose.db.yml\n' >> .env
  log "own database enabled in .env. It starts empty: data in ../postgres is not copied (../README.md, One database per tool)"
fi
if own_db; then
  command -v openssl >/dev/null || { log "ERROR: openssl is required"; exit 1; }
  mkdir -p secrets && chmod 700 secrets
  for name in postgres_superuser_password keycloak_db_password postgres_exporter_password; do
    [ -s "secrets/$name" ] && { log "secrets/$name exists, kept"; continue; }
    (umask 077 && openssl rand -base64 48 | tr -dc 'A-Za-z0-9' | head -c 32 > "secrets/$name")
    # Read by several container uids; the 0700 directory keeps other host users out.
    chmod 0444 "secrets/$name"
    log "secrets/$name created"
  done
fi

mkdir -p secrets
chmod 700 secrets
file=secrets/keycloak_admin_password
if [ -s "$file" ]; then
  log "$file exists, kept"
else
  (umask 077 && openssl rand -base64 48 | tr -dc 'A-Za-z0-9' | head -c 32 > "$file")
  log "$file created"
fi
# The container runs as uid 1000 and must read it; the 0700 directory keeps other host users out.
chmod 0444 "$file"

docker network inspect devops-net >/dev/null 2>&1 \
  || log "network devops-net missing: docker network create devops-net"
# Postgres first: stops here, with the fix, when ../postgres is not ready for Keycloak.
scripts/check-postgres.sh --if-running
log "next: docker compose build && scripts/check-postgres.sh && docker compose up -d --wait (README, First start)"
