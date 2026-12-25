#!/usr/bin/env bash
# Online backup of the application PostgreSQL: the roles (pg_dumpall --globals-only, includes password hashes) and one
# pg_dump custom-format file per database (orders, users, ...: whatever exists). Each dump is consistent on
# its own; databases are dumped one after the other, not at a single point in time.
# Writes <backup-dir>/postgres-app-<UTC timestamp>/ with a SHA256SUMS; the folder appears only when complete.
# The superuser password is read from the mounted secret inside the container, never on a command line.
#
# Usage: scripts/backup.sh [--keep N] [backup-dir]     (default: ./backups, keep everything)
#   --keep N   after a successful backup, delete all but the N newest postgres-app-* backups in backup-dir
# Env:   POSTGRES_BACKUP_CONTAINER (default: postgres-app)
# The result is on the same host as the data: copy it elsewhere (README "Backup and restore").
set -euo pipefail
cd "$(dirname "$0")/.."

log() { printf '%s backup: %s\n' "$(date -u +%FT%TZ)" "$*" >&2; }
die() { log "ERROR: $*"; exit 1; }
sha256() { if command -v sha256sum >/dev/null; then sha256sum "$@"; else shasum -a 256 "$@"; fi; }

container=${POSTGRES_BACKUP_CONTAINER:-postgres-app}
keep=0
backup_dir=backups
while [ "$#" -gt 0 ]; do
  case "$1" in
    --keep) keep=${2:-}; [[ "$keep" =~ ^[1-9][0-9]*$ ]] || die "--keep needs a number >= 1"; shift ;;
    -*) echo "usage: $0 [--keep N] [backup-dir]" >&2; exit 2 ;;
    *) backup_dir=$1 ;;
  esac
  shift
done

in_pg() { # in_pg <program> [args...]: run a client program in the container as the superuser
  # shellcheck disable=SC2016 # expanded inside the container
  docker exec "$container" sh -c \
    'PGPASSWORD="$(cat /run/secrets/postgres_superuser_password)" PGUSER="$POSTGRES_USER" exec "$@"' sh "$@"
}

in_pg pg_isready -q || die "PostgreSQL in container $container does not accept connections"

umask 077
mkdir -p "$backup_dir"
chmod 700 "$backup_dir"
out="$backup_dir/postgres-app-$(date -u +%Y%m%dT%H%M%SZ)"
part="$out.part"
[ ! -e "$out" ] || die "$out already exists"
mkdir "$part"
trap 'rm -rf "$part"' EXIT

log "roles -> globals.sql"
in_pg pg_dumpall --globals-only > "$part/globals.sql"
[ -s "$part/globals.sql" ] || die "globals.sql is empty"

databases=$(in_pg psql -XAtq -v ON_ERROR_STOP=1 -d postgres \
  -c "SELECT datname FROM pg_database WHERE datallowconn AND NOT datistemplate ORDER BY datname")
[ -n "$databases" ] || die "no database found"
for db in $databases; do
  [[ "$db" =~ ^[A-Za-z0-9_-]+$ ]] || die "database name '$db' is not supported by this script"
  log "$db -> $db.dump"
  in_pg pg_dump -Fc -d "$db" < /dev/null > "$part/$db.dump"
  [ "$(head -c 5 "$part/$db.dump")" = PGDMP ] || die "$db.dump is not a pg_dump archive"
done

(cd "$part" && sha256 globals.sql ./*.dump > SHA256SUMS)
mv "$part" "$out"
trap - EXIT
log "OK $out ($(du -sh "$out" | cut -f1))"

if [ "$keep" -gt 0 ]; then
  # Names sort by time. Only complete backups made by this script match.
  find "$backup_dir" -mindepth 1 -maxdepth 1 -type d -name 'postgres-app-????????T??????Z' | sort -r \
    | tail -n "+$((keep + 1))" | while IFS= read -r old; do
      rm -rf "$old"
      log "removed $old (--keep $keep)"
    done
fi
