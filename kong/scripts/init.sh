#!/usr/bin/env bash
# First-time setup of Kong: .env (compose settings) from env/.env.example. Kong has no secret of its own: its database password is
# ../postgres/secrets/kong_pg_password, created by the postgres stack. Never overwrites an existing file.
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

if [ -e .env ]; then
  log ".env exists, kept"
else
  (umask 077 && cp env/.env.example .env)
  log ".env created from env/.env.example"
fi

if $want_own_db && ! own_db; then
  if grep -q '^COMPOSE_FILE=' .env; then
    log "ERROR: .env already sets COMPOSE_FILE: add compose.db.yml to it by hand, then rerun"
    exit 1
  fi
  printf '\n# Own PostgreSQL (kong-db). Remove this line to go back to ../postgres.\nCOMPOSE_FILE=compose.yml:compose.db.yml\n' >> .env
  log "own database enabled in .env. It starts empty: data in ../postgres is not copied (../README.md, One database per tool)"
fi
if own_db; then
  command -v openssl >/dev/null || { log "ERROR: openssl is required"; exit 1; }
  mkdir -p secrets && chmod 700 secrets
  for name in postgres_superuser_password kong_pg_password postgres_exporter_password; do
    [ -s "secrets/$name" ] && { log "secrets/$name exists, kept"; continue; }
    (umask 077 && openssl rand -base64 48 | tr -dc 'A-Za-z0-9' | head -c 32 > "secrets/$name")
    # Read by several container uids; the 0700 directory keeps other host users out.
    chmod 0444 "secrets/$name"
    log "secrets/$name created"
  done
fi

own_db || [ -s ../postgres/secrets/kong_pg_password ] \
  || log "../postgres/secrets/kong_pg_password missing: set up ../postgres first (bundle it next to this folder, run its init)"
docker network inspect devops-net >/dev/null 2>&1 \
  || log "network devops-net missing: docker network create devops-net"
log "next: make build && make up && make sync (README, Quick start)"
