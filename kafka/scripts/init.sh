#!/usr/bin/env bash
# First-time setup of the Kafka stack: .env from .env.example with a generated KAFKA_CLUSTER_ID, and the
# Kafka UI password in secrets/. Never overwrites an existing file; never prints a secret value.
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

# KRaft cluster id = 16 random bytes, base64url without padding (same format as kafka-storage random-uuid).
if grep -q -E '^KAFKA_CLUSTER_ID=(GENERATED_BY_SCRIPTS_INIT)?$' .env; then
  id=$(openssl rand 16 | openssl base64 | tr '+/' '-_' | tr -d '=\n')
  sed -i.bak "s/^KAFKA_CLUSTER_ID=.*/KAFKA_CLUSTER_ID=${id}/" .env && rm -f .env.bak
  log "KAFKA_CLUSTER_ID generated in .env"
fi

mkdir -p secrets && chmod 700 secrets
f=secrets/kafka_ui_admin_password
if [ -s "$f" ]; then
  log "$f exists, kept"
else
  (umask 077 && openssl rand -base64 24 | tr -d '\n' > "$f")
  log "$f created"
fi
chmod 0444 "$f"   # the kafka-ui container runs as uid 100 and must read it; the 0700 directory protects it

docker network inspect devops-net >/dev/null 2>&1 \
  || log "network devops-net missing: docker network create devops-net"
log "review .env: KAFKA_STACK_TAG, KAFKA_ADVERTISED_LISTENERS (EXTERNAL host), KAFKA_BIND_IP, limits"
