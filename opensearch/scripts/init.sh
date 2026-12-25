#!/usr/bin/env bash
# First-time setup: .env from .env.example, passwords, own CA and node certificate in secrets/.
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
  done < <(grep -E '^[A-Za-z_][A-Za-z0-9_]*=' .env.example | grep -v '^COMPOSE_PROFILES=')
else
  (umask 077 && cp .env.example .env)
  log ".env created from .env.example: review OPENSEARCH_HEAP_SIZE / OPENSEARCH_MEM_LIMIT"
fi

mkdir -p secrets
chmod 700 secrets
for name in os_admin_password os_dashboards_password os_fluentbit_password os_dashboards_cookie_key; do
  if [ -s "secrets/$name" ]; then
    log "secrets/$name exists, kept"
  else
    # Hex: safe in YAML, curl config and Fluent Bit without escaping.
    (umask 077 && openssl rand -hex 24 | tr -d '\n' > "secrets/$name")
    log "secrets/$name created"
  fi
done

if [ -s secrets/ca.crt ] && [ -s secrets/node.crt ] && [ -s secrets/node.key ]; then
  log "certificates exist, kept"
else
  [ ! -e secrets/ca.crt ] && [ ! -e secrets/node.crt ] || { log "ERROR: incomplete certificate set in secrets/"; exit 1; }
  tmp=$(mktemp -d)
  trap 'rm -rf "$tmp"' EXIT
  cat > "$tmp/ext.cnf" <<'CNF'
[req]
distinguished_name = dn
[dn]
[ca]
basicConstraints = critical,CA:TRUE
keyUsage = critical,keyCertSign,cRLSign
subjectKeyIdentifier = hash
[node]
basicConstraints = CA:FALSE
keyUsage = critical,digitalSignature,keyEncipherment
extendedKeyUsage = serverAuth,clientAuth
subjectAltName = DNS:opensearch,DNS:localhost,IP:127.0.0.1
CNF
  (
    umask 077
    openssl genpkey -algorithm RSA -pkeyopt rsa_keygen_bits:3072 -out secrets/ca.key 2>/dev/null
    openssl req -x509 -new -key secrets/ca.key -sha256 -days 3650 -subj "/O=devops-stacks/CN=devops-stacks-opensearch-ca" \
      -config "$tmp/ext.cnf" -extensions ca -out secrets/ca.crt
    # genpkey writes PKCS#8, the only key format OpenSearch reads.
    openssl genpkey -algorithm RSA -pkeyopt rsa_keygen_bits:3072 -out secrets/node.key 2>/dev/null
    openssl req -new -key secrets/node.key -subj "/O=devops-stacks/CN=opensearch" -config "$tmp/ext.cnf" -out "$tmp/node.csr"
    openssl x509 -req -in "$tmp/node.csr" -CA secrets/ca.crt -CAkey secrets/ca.key -set_serial "0x$(openssl rand -hex 16)" \
      -days 825 -sha256 -extfile "$tmp/ext.cnf" -extensions node -out secrets/node.crt 2>/dev/null
  )
  log "CA and node certificate created (node.crt expires in 825 days)"
fi
# Containers run as uid 1000 and must read these; the 0700 directory keeps other host users out. ca.key is not mounted.
chmod 0444 secrets/os_* secrets/ca.crt secrets/node.crt secrets/node.key
chmod 0400 secrets/ca.key 2>/dev/null || true

docker network inspect devops-net >/dev/null 2>&1 \
  || log "network devops-net missing: docker network create devops-net"
if [ "$(uname -s)" = Linux ] && [ "$(cat /proc/sys/vm/max_map_count 2>/dev/null || echo 0)" -lt 262144 ]; then
  log "vm.max_map_count is below 262144: see README, Setup"
fi
log "next: docker compose build && docker compose up -d --wait"
