#!/usr/bin/env bash
# First-time setup of the shared PostgreSQL: .env from .env.example and every password in secrets/ (also the
# ones kong, peerdb, keycloak, metabase and monitor read from ../postgres/secrets). Never overwrites an existing file.
# Roles and databases are created later, once the container is healthy: scripts/provision.sh apply.
set -euo pipefail
cd "$(dirname "$0")/.."

log() { printf 'init: %s\n' "$*" >&2; }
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
  log ".env created from .env.example"
fi

scripts/provision.sh secrets

docker network inspect devops-net >/dev/null 2>&1 \
  || log "network devops-net missing: docker network create devops-net"
log "next: docker compose build && docker compose up -d, then scripts/provision.sh apply"
