#!/usr/bin/env bash
# First-time setup: .env from .env.example and the admin password in secrets/.
# Never overwrites an existing file and never prints a secret.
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
  done < <(grep -E '^[A-Za-z_][A-Za-z0-9_]*=' .env.example)
else
  (umask 077 && cp .env.example .env)
  log ".env created from .env.example: review CLICKHOUSE_MEM_LIMIT / CLICKHOUSE_CPUS"
fi

mkdir -p secrets
chmod 700 secrets
if [ -s secrets/ch_admin_password ]; then
  log "secrets/ch_admin_password exists, kept"
else
  (umask 077 && openssl rand -hex 24 | tr -d '\n' > secrets/ch_admin_password)
  log "secrets/ch_admin_password created"
fi
# The container runs as uid 101 and must read it; the 0700 directory keeps other host users out.
chmod 0444 secrets/ch_admin_password

docker network inspect devops-net >/dev/null 2>&1 \
  || log "network devops-net missing: docker network create devops-net"
log "next: docker compose build && docker compose up -d --wait"
