#!/usr/bin/env bash
# First-time setup: .env from .env.example, the S3 admin keys, the filer JWT key and the web UI password in secrets/.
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
  log ".env created from .env.example: review SEAWEEDFS_MEM_LIMIT / GOMEMLIMIT"
fi

mkdir -p secrets
chmod 700 secrets
new_secret() { # new_secret <name> <random bytes>
  if [ -s "secrets/$1" ]; then
    log "secrets/$1 exists, kept"
  else
    (umask 077 && openssl rand -hex "$2" | tr -d '\n' > "secrets/$1")
    log "secrets/$1 created"
  fi
  # The container runs as uid 1000 and must read it; the 0700 directory keeps other host users out.
  chmod 0444 "secrets/$1"
}
new_secret s3_admin_access_key 10
new_secret s3_admin_secret_key 32
new_secret filer_jwt_key 32
new_secret admin_ui_password 16

docker network inspect devops-net >/dev/null 2>&1 \
  || log "network devops-net missing: docker network create devops-net"
log "next: docker compose build && scripts/scan.sh && docker compose up -d --wait"
