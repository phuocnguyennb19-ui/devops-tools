#!/usr/bin/env bash
# Restore ONE database from a scripts/backup.sh folder into the running PostgreSQL.
#   default   restore into a NEW database <db>_restore: nothing existing is touched. Use it for restore drills, or to
#             check the data before switching
#   --replace DESTRUCTIVE: drop the objects of database <db> that are in the dump and recreate them, in one
#             transaction (an error leaves the database as it was). Stop the stack that uses it first
# Roles must exist: on a new server run scripts/provision.sh apply first (globals.sql is kept for reference).
#
# Usage: scripts/restore.sh <backup-folder> <db> [--replace] [--yes]
# Env:   POSTGRES_BACKUP_CONTAINER (default: postgres-app)
set -euo pipefail

log() { printf '%s restore: %s\n' "$(date -u +%FT%TZ)" "$*" >&2; }
die() { log "ERROR: $*"; exit 1; }
usage() { echo "usage: $0 <backup-folder> <db> [--replace] [--yes]" >&2; exit 2; }
sha256() { if command -v sha256sum >/dev/null; then sha256sum "$@"; else shasum -a 256 "$@"; fi; }

container=${POSTGRES_BACKUP_CONTAINER:-postgres-app}
replace=false
assume_yes=false
args=()
for arg in "$@"; do
  case "$arg" in
    --replace) replace=true ;;
    --yes) assume_yes=true ;;
    -*) usage ;;
    *) args+=("$arg") ;;
  esac
done
[ "${#args[@]}" -eq 2 ] || usage
folder=${args[0]}
db=${args[1]}
[[ "$db" =~ ^[A-Za-z0-9_-]+$ ]] || die "invalid database name '$db'"
dump="$folder/$db.dump"
[ -s "$dump" ] || die "$dump not found"
(cd "$folder" && sha256 -c SHA256SUMS >/dev/null) || die "checksum mismatch in $folder"
log "checksum OK"

in_pg() {
  # shellcheck disable=SC2016 # expanded inside the container
  docker exec -i "$container" sh -c \
    'PGPASSWORD="$(cat /run/secrets/postgres_superuser_password)" PGUSER="$POSTGRES_USER" exec "$@"' sh "$@"
}
in_pg pg_isready -q < /dev/null || die "PostgreSQL in container $container does not accept connections"

if $replace; then
  target=$db
  log "target: database $target in $container, EXISTING DATA IS REPLACED"
  if ! $assume_yes; then
    printf 'Type the database name to continue: ' >&2
    read -r answer
    [ "$answer" = "$db" ] || die "aborted"
  fi
  in_pg pg_restore --single-transaction --exit-on-error --clean --if-exists -d "$target" < "$dump"
else
  target="${db}_restore"
  owner=$(in_pg psql -XAtq -v ON_ERROR_STOP=1 -d postgres \
    -c "SELECT pg_get_userbyid(datdba) FROM pg_database WHERE datname = '$db'" < /dev/null)
  # createdb fails when the target exists, so an earlier restore is never overwritten.
  in_pg createdb -T template0 ${owner:+-O "$owner"} "$target" < /dev/null
  in_pg psql -Xq -v ON_ERROR_STOP=1 -d postgres -c "REVOKE ALL ON DATABASE \"$target\" FROM PUBLIC" < /dev/null
  in_pg pg_restore --single-transaction --exit-on-error -d "$target" < "$dump"
fi
log "OK $db restored into database $target"
