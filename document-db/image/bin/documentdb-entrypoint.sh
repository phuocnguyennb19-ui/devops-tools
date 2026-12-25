#!/bin/sh
# mongod rejects a keyfile readable by group/other, and the TLS private key must not be either; but the secrets
# are bind-mounted 0444 (host-owned) so that uid 999 can read them. Copy both to the tmpfs /run/documentdb as
# 0400 owned by this user, then hand over to the upstream entrypoint (root user init with
# MONGO_INITDB_ROOT_PASSWORD_FILE, which runs that first start with --tlsMode allowTLS on 127.0.0.1).
set -eu

install_private() { # install_private <secret name> <file under /run/documentdb>
  src="/run/secrets/$1"
  dst="/run/documentdb/$2"
  [ -s "$src" ] || { echo "documentdb-entrypoint: $src missing or empty" >&2; exit 1; }
  rm -f "$dst"
  cp "$src" "$dst"
  chmod 0400 "$dst"
}

install_private documentdb_keyfile keyfile
install_private documentdb_tls_server server.pem

# Every node gets the same .env, but only the primary mounts the root password. A member that created its own root
# user on first start could not join the replica set, so the others must not run the root user init.
[ -e /run/secrets/documentdb_root_password ] || unset MONGO_INITDB_ROOT_USERNAME MONGO_INITDB_ROOT_PASSWORD_FILE

exec docker-entrypoint.sh "$@"
