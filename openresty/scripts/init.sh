#!/usr/bin/env bash
# First-time setup of the OpenResty gateway: .env from .env.example (UID, port, limits; no secrets).
# Never overwrites an existing file.
set -euo pipefail
cd "$(dirname "$0")/.."

log() { printf 'init: %s\n' "$*" >&2; }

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

docker network inspect devops-net >/dev/null 2>&1 \
  || log "network devops-net missing: docker network create devops-net"
log "next: make build && make test && make up (README, Quick start)"
