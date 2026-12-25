#!/usr/bin/env bash
# Restore a backup from scripts/backup.sh into the running replica set: mongorestore --oplogReplay on the primary
# as the root user, over TLS. The password goes into a 0600 config file on the container's tmpfs.
#   default   merge: documents whose _id already exists are kept (duplicate-key errors are reported, not fatal)
#   --drop    DESTRUCTIVE: every collection in the backup is dropped before it is restored
# The backup also holds admin.system.users: afterwards run
#   docker compose up -d --force-recreate documentdb-init
# so the compass and backup users get their passwords from secrets/ again. The root password may revert to the
# one at backup time: keep secrets/documentdb_root_password in sync (db.changeUserPassword).
#
# Usage: scripts/restore.sh <backup.archive.gz> [--drop] [--yes]
# Env:   DOCUMENTDB_RESTORE_CONTAINER (default: documentdb-primary)
set -euo pipefail
cd "$(dirname "$0")/.."

container="${DOCUMENTDB_RESTORE_CONTAINER:-documentdb-primary}"
backup=""
drop=false
assume_yes=false
for arg in "$@"; do
  case "$arg" in
    --drop) drop=true ;;
    --yes) assume_yes=true ;;
    -*) echo "usage: $0 <backup.archive.gz> [--drop] [--yes]" >&2; exit 2 ;;
    *) backup=$arg ;;
  esac
done

log() { printf '%s restore: %s\n' "$(date -u +%FT%TZ)" "$*" >&2; }
die() { log "ERROR: $*"; exit 1; }
sha256() { if command -v sha256sum >/dev/null; then sha256sum "$@"; else shasum -a 256 "$@"; fi; }

[ -n "$backup" ] || die "usage: $0 <backup.archive.gz> [--drop] [--yes]"
[ -f "$backup" ] || die "$backup not found"
[ "$(docker inspect -f '{{.State.Health.Status}}' "$container" 2>/dev/null)" = healthy ] \
  || die "container $container is not running and healthy"

if [ -f "$backup.sha256" ]; then
  (cd "$(dirname "$backup")" && sha256 -c "$(basename "$backup").sha256" >/dev/null) || die "checksum mismatch for $backup"
  log "checksum OK"
else
  log "no $backup.sha256, skipping checksum"
fi
gzip -t "$backup" || die "$backup is not a valid gzip file"

mode="merge (existing documents kept)"
drop_arg=""
if $drop; then
  mode="DROP every collection in the backup, then restore"
  drop_arg="--drop"
fi
log "target: $container, mode: $mode"
if ! $assume_yes; then
  printf 'Type "restore" to continue: ' >&2
  read -r answer
  [ "$answer" = restore ] || die "aborted"
fi

# shellcheck disable=SC2016 # expanded inside the container
gzip -dc "$backup" | docker exec -i -e DROP_ARG="$drop_arg" "$container" sh -c '
  set -eu
  umask 077
  cfg=$(mktemp /tmp/mongorestore.XXXXXX)
  trap "rm -f \"$cfg\"" EXIT
  printf "password: %s\n" "$(cat /run/secrets/documentdb_root_password)" > "$cfg"
  # shellcheck disable=SC2086
  mongorestore --config="$cfg" --archive --oplogReplay $DROP_ARG \
    --uri="mongodb://${MONGO_INITDB_ROOT_USERNAME}@localhost:27017/?authSource=admin&directConnection=true&tls=true&tlsCAFile=/run/secrets/documentdb_tls_ca"
'
log "OK restored $backup; now: docker compose up -d --force-recreate documentdb-init"
