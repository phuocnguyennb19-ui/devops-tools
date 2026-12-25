#!/usr/bin/env bash
# First-time setup of Elasticsearch/Kibana: .env from .env.example and the four files in secrets/ (README, "First-time
# setup"). Never overwrites an existing file and never prints a secret.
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
  log ".env created from .env.example: review ES_HEAP_SIZE/ES_MEM_LIMIT and the KIBANA_* URL settings"
fi

mkdir -p secrets
chmod 700 secrets
for name in es_admin_password es_app_password es_kibana_password kibana_encryption_key; do
  file="secrets/${name}"
  if [ -s "$file" ]; then
    log "$file exists, kept"
  else
    # Base64 characters only (the entrypoints reject anything else): 44 characters, above both minimums (16 / 32).
    (umask 077 && openssl rand -base64 32 | tr -d '\n' > "$file")
    log "$file created"
  fi
  # The containers run as uid 1000 and must read it; the 0700 directory keeps other host users out.
  chmod 0444 "$file"
done
log "back up secrets/kibana_encryption_key outside this host: encrypted Kibana saved objects need it"

docker network inspect devops-net >/dev/null 2>&1 \
  || log "network devops-net missing: docker network create devops-net"
if [ "$(uname -s)" = Linux ] && [ "$(cat /proc/sys/vm/max_map_count 2>/dev/null || echo 0)" -lt 262144 ]; then
  log "vm.max_map_count is below 262144: see README, First-time setup, step 4"
fi
log "next: docker compose build && docker compose up -d --wait"
