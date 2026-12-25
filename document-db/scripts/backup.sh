#!/usr/bin/env bash
# Online, consistent backup of the whole replica set: mongodump --oplog from the secondary (the primary keeps
# serving), as the MongoDB user "backup" (built-in role backup only), over TLS. Writes
# <backup-dir>/documentdb-<UTC timestamp>.archive.gz plus a .sha256 next to it; the file appears only when complete.
# The password goes into a 0600 config file on the container's tmpfs, never on a command line.
#
# Usage: scripts/backup.sh [backup-dir]       (default: ./backups)
# Env:   DOCUMENTDB_BACKUP_CONTAINER (default: documentdb-secondary)
set -euo pipefail
cd "$(dirname "$0")/.."

container="${DOCUMENTDB_BACKUP_CONTAINER:-documentdb-secondary}"
backup_dir="${1:-backups}"

log() { printf '%s backup: %s\n' "$(date -u +%FT%TZ)" "$*" >&2; }
die() { log "ERROR: $*"; exit 1; }
sha256() { if command -v sha256sum >/dev/null; then sha256sum "$@"; else shasum -a 256 "$@"; fi; }

[ "$(docker inspect -f '{{.State.Health.Status}}' "$container" 2>/dev/null)" = healthy ] \
  || die "container $container is not running and healthy"

mkdir -p "$backup_dir"
chmod 700 "$backup_dir"
out="$backup_dir/documentdb-$(date -u +%Y%m%dT%H%M%SZ).archive.gz"
part="$out.part"
trap 'rm -f "$part"' EXIT

log "mongodump --oplog from $container"
# shellcheck disable=SC2016 # expanded inside the container
(umask 077 && docker exec "$container" sh -c '
  set -eu
  umask 077
  cfg=$(mktemp /tmp/mongodump.XXXXXX)
  trap "rm -f \"$cfg\"" EXIT
  printf "password: %s\n" "$(cat /run/secrets/documentdb_backup_password)" > "$cfg"
  mongodump --quiet --config="$cfg" --oplog --archive \
    --uri="mongodb://backup@localhost:27017/?authSource=admin&directConnection=true&readPreference=secondaryPreferred&tls=true&tlsCAFile=/run/secrets/documentdb_tls_ca"
' | gzip -6 > "$part")

gzip -t "$part" || die "$part is not a valid gzip file"
[ "$(gzip -dc "$part" | head -c 4 | od -An -tx1 | tr -d ' \n')" = "6de29981" ] \
  || die "$part does not start with the mongodump archive magic number"
mv "$part" "$out"
trap - EXIT
(cd "$backup_dir" && sha256 "$(basename "$out")" > "$(basename "$out").sha256")
log "OK $out ($(wc -c < "$out" | tr -d ' ') bytes)"
