#!/usr/bin/env bash
# First-time setup of the document-db stack: .env from .env.example, then every file in secrets/ that is missing.
# Never overwrites an existing file; never prints a secret value.
#   documentdb_keyfile            replica-set internal auth (shared by the three nodes)
#   documentdb_root_password      root user DOCUMENTDB_ROOT_USER
#   documentdb_compass_password   MongoDB user "compass" (Compass Web)
#   documentdb_backup_password    MongoDB user "backup" (scripts/backup.sh)
#   documentdb_peerdb_password    MongoDB user DOCUMENTDB_PEERDB_USER (PeerDB source)
#   compass_basic_auth_password   Compass Web login (basic auth)
#   compass_session_secret        Compass Web session cookie (OIDC)
#   compass_oidc_client_secret    left EMPTY: paste the Keycloak client secret when OIDC is enabled
#   tls/ca.key, tls/ca.pem        stack CA; ca.key stays on the host, never mounted
#   documentdb_tls_ca             CA certificate (copy of tls/ca.pem) for servers and clients
#   documentdb_tls_server         server key + certificate for every node (SAN: the 3 container names,
#                                 localhost, 127.0.0.1, plus DOCUMENTDB_TLS_EXTRA_SAN, e.g. DNS:db.example.internal)
# The replica set and the users are created by the documentdb-init service on `docker compose up`.
# Renew the server certificate: delete secrets/documentdb_tls_server, rerun, then
# `docker compose up -d --force-recreate`.
set -euo pipefail
cd "$(dirname "$0")/.."

log() { printf 'init: %s\n' "$*" >&2; }
command -v openssl >/dev/null || { log "ERROR: openssl is required"; exit 1; }

CA_DAYS=3650
SERVER_DAYS=397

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

mkdir -p secrets/tls && chmod 700 secrets secrets/tls

# Passwords: [A-Za-z0-9] only, they are used verbatim in connection URIs.
for name in documentdb_root_password documentdb_compass_password documentdb_backup_password \
  documentdb_peerdb_password compass_basic_auth_password compass_session_secret; do
  f="secrets/${name}"
  if [ -s "$f" ]; then
    log "$f exists, kept"
  else
    (umask 077 && openssl rand -base64 48 | tr -dc 'A-Za-z0-9' | head -c 32 > "$f")
    log "$f created"
  fi
done

f=secrets/compass_oidc_client_secret
[ -e "$f" ] || { (umask 077 && : > "$f"); log "$f created empty (only needed with COMPASS_OIDC_ISSUER)"; }

# Replica-set key: 6..1024 base64 characters.
f=secrets/documentdb_keyfile
if [ -s "$f" ]; then
  log "$f exists, kept"
else
  (umask 077 && openssl rand -base64 756 | tr -d '\n' > "$f")
  log "$f created"
fi

# Stack CA (private key never leaves secrets/tls/).
if [ -s secrets/tls/ca.key ] && [ -s secrets/tls/ca.pem ]; then
  log "secrets/tls/ca.{key,pem} exist, kept"
else
  (umask 077 && openssl req -x509 -newkey rsa:4096 -sha256 -nodes -days "$CA_DAYS" \
    -subj "/CN=documentdb-stack CA" -keyout secrets/tls/ca.key -out secrets/tls/ca.pem \
    -addext "basicConstraints=critical,CA:TRUE,pathlen:0" -addext "keyUsage=critical,keyCertSign,cRLSign" \
    2>/dev/null)
  rm -f secrets/documentdb_tls_server   # a new CA invalidates the old server certificate
  log "secrets/tls/ca.{key,pem} created (valid ${CA_DAYS} days)"
fi
if ! cmp -s secrets/tls/ca.pem secrets/documentdb_tls_ca; then
  rm -f secrets/documentdb_tls_ca   # 0444 after a previous run
  cp secrets/tls/ca.pem secrets/documentdb_tls_ca
  log "secrets/documentdb_tls_ca updated from secrets/tls/ca.pem"
fi

# Server certificate shared by the three nodes. serverAuth + clientAuth: members also present it to each other.
f=secrets/documentdb_tls_server
if [ -s "$f" ]; then
  log "$f exists, kept"
else
  san="DNS:documentdb-primary,DNS:documentdb-secondary,DNS:documentdb-arbiter,DNS:localhost,IP:127.0.0.1"
  extra=$(sed -n 's/^DOCUMENTDB_TLS_EXTRA_SAN=//p' .env | tail -n1)
  [ -z "$extra" ] || san="${san},${extra}"
  tmp=$(mktemp -d secrets/tls/tmp.XXXXXX)
  trap 'rm -rf "$tmp"' EXIT
  (umask 077 && openssl req -new -newkey rsa:3072 -nodes -subj "/CN=documentdb-stack" \
    -keyout "$tmp/server.key" -out "$tmp/server.csr" 2>/dev/null)
  printf 'subjectAltName=%s\nextendedKeyUsage=serverAuth,clientAuth\nkeyUsage=critical,digitalSignature,keyEncipherment\nbasicConstraints=critical,CA:FALSE\n' \
    "$san" > "$tmp/ext.cnf"
  openssl x509 -req -sha256 -days "$SERVER_DAYS" -in "$tmp/server.csr" -CA secrets/tls/ca.pem \
    -CAkey secrets/tls/ca.key -CAcreateserial -CAserial secrets/tls/ca.srl -extfile "$tmp/ext.cnf" \
    -out "$tmp/server.crt" 2>/dev/null
  (umask 077 && cat "$tmp/server.key" "$tmp/server.crt" > "$f")
  log "$f created (valid ${SERVER_DAYS} days, SAN ${san})"
fi
openssl verify -CAfile secrets/documentdb_tls_ca "$f" >/dev/null || { log "ERROR: $f is not signed by the stack CA"; exit 1; }
openssl x509 -in "$f" -noout -checkend $((30 * 86400)) >/dev/null \
  || log "WARNING: $f expires within 30 days: delete it and rerun $0"

# Containers run as uid 999 (mongod) and 1000 (compass-web) and must read the mounted files; the 0700 directory
# keeps other host users out. mongod copies the keyfile and the TLS key to 0400 files at start.
chmod 0444 secrets/documentdb_* secrets/compass_*
chmod 0400 secrets/tls/ca.key

docker network inspect devops-net >/dev/null 2>&1 \
  || log "network devops-net missing: docker network create devops-net"
log "next: review .env (DOCUMENTDB_STACK_TAG, COMPASS_ACCESS, limits), docker compose build && docker compose up -d"
