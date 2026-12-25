#!/usr/bin/env bash
# Check the shared PostgreSQL (../postgres) is ready for Keycloak, before `docker compose up`. Stops at the first
# problem and prints the commands that fix it. Never prints a password (only compares SHA-256 hashes).
#   1. ../postgres is a version that knows Keycloak (compose.yml mounts keycloak_db_password)
#   2. ../postgres/secrets/keycloak_db_password exists
#   3. the running postgres container has that secret mounted, with the same content as the host file
#   4. role keycloak can log in to database keycloak with that password
#
# Usage: scripts/check-postgres.sh [--if-running]
#   --if-running  skip checks 3-4 (exit 0) when the postgres container is not running yet (first install)
set -euo pipefail
cd "$(dirname "$0")/.."

pg_dir=../postgres
pg_container=${PG_CONTAINER:-postgres}   # container_name in ../postgres/compose.yml
secret=keycloak_db_password
if_running=false
case "${1:-}" in
  "") ;;
  --if-running) if_running=true ;;
  *) echo "usage: $0 [--if-running]" >&2; exit 2 ;;
esac

ok()   { printf 'check-postgres: OK   %s\n' "$*" >&2; }
fail() { printf 'check-postgres: FAIL %s\n' "$1" >&2; shift; printf '  fix: %s\n' "$@" >&2; exit 1; }
sha()  { if command -v sha256sum >/dev/null; then sha256sum | cut -d' ' -f1; else shasum -a 256 | cut -d' ' -f1; fi; }

# Own database (compose.db.yml): compose waits for keycloak-db to be healthy, only the password files are needed.
if grep -qE '^COMPOSE_FILE=.*compose\.db\.yml' .env 2>/dev/null; then
  for name in postgres_superuser_password postgres_exporter_password "$secret"; do
    [ -s "secrets/$name" ] || fail "secrets/$name missing" "scripts/init.sh --own-db"
  done
  ok "own database keycloak-db (compose.db.yml), ../postgres is not used"
  exit 0
fi

[ -f "$pg_dir/compose.yml" ] || fail "$pg_dir/compose.yml not found" \
  "unpack postgres next to this folder (devops-stacks-setup.sh / postgres-setup.sh --dir <parent>)"
{ grep -q "$secret" "$pg_dir/compose.yml" && grep -q "$secret" "$pg_dir/scripts/provision.sh"; } \
  || fail "$pg_dir is an old version without Keycloak ($secret not in compose.yml / provision.sh)" \
    "cp -a $pg_dir $pg_dir.bak-\$(date +%Y%m%d%H%M)" \
    "bash postgres-setup.sh --dir $(cd "$pg_dir/.." && pwd) --force   # keeps .env and secrets"
ok "$pg_dir knows Keycloak"

[ -s "$pg_dir/secrets/$secret" ] || fail "$pg_dir/secrets/$secret missing" \
  "(cd $pg_dir && scripts/provision.sh secrets)"
ok "$pg_dir/secrets/$secret exists"

if [ "$(docker inspect -f '{{.State.Running}}' "$pg_container" 2>/dev/null)" != true ]; then
  if $if_running; then
    ok "container $pg_container not running yet: start it, run provision.sh apply, then rerun this check"
    exit 0
  fi
  fail "container $pg_container is not running" "(cd $pg_dir && docker compose up -d --wait)"
fi

host_hash=$(sha < "$pg_dir/secrets/$secret")
container_hash=$(docker exec "$pg_container" cat "/run/secrets/$secret" 2>/dev/null | sha) || true
empty_hash=$(printf '' | sha)
if [ -z "$container_hash" ] || [ "$container_hash" = "$empty_hash" ] || [ "$container_hash" != "$host_hash" ]; then
  fail "container $pg_container does not have the current $secret mounted (created before it existed, or not recreated)" \
    "(cd $pg_dir && docker compose up -d --force-recreate --wait)   # restarts postgres for a few seconds" \
    "(cd $pg_dir && scripts/provision.sh apply)"
fi
ok "container $pg_container has the current $secret"

# TCP to 127.0.0.1 inside the container: the same SCRAM password check Keycloak goes through.
# shellcheck disable=SC2016  # expanded by the container's shell
if docker exec "$pg_container" sh -c \
     'PGPASSWORD="$(cat /run/secrets/'"$secret"')" psql -h 127.0.0.1 -U keycloak -d keycloak -tAc "SELECT 1"' \
     >/dev/null 2>&1; then
  ok "role keycloak logs in to database keycloak"
else
  fail "role keycloak cannot log in to database keycloak with $secret (role/database missing or other password)" \
    "(cd $pg_dir && scripts/provision.sh apply)   # creates them and sets the password from the file"
fi
