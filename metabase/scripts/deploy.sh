#!/usr/bin/env bash
# Operate the Metabase stack. Run from anywhere; uses this folder's .env.
#   secrets       create the missing keys in secrets/ (never overwrites an existing one)
#   check         render compose, lint, Trivy gate on the image; reports in reports/
#   build         build the image (tag = METABASE_VERSION; an existing tag is kept as <tag>-previous), then check
#   up            check, verify ../postgres, start or update, wait until healthy, record the release in .deploy-history
#   down          stop and remove the container (the database lives in ../postgres and is not touched)
#   status        container state and Metabase's /api/health
#   backup        pg_dump of database metabase into backups/ (do this before every upgrade)
#   restore FILE  replace database metabase with a dump (asks for confirmation)
set -euo pipefail

cd "$(dirname "$0")/.."
[ -f .env ] || { echo ".env missing: run scripts/init.sh" >&2; exit 1; }

env_value() { sed -n "s/^$1=//p" .env | tail -n1; }
REGISTRY=$(env_value IMAGE_REGISTRY)
MB_VERSION=$(env_value METABASE_VERSION)
BIND=$(env_value METABASE_BIND_IP)
PORT=$(env_value METABASE_PORT)
MB_IMAGE="${REGISTRY:-registry.example.com/devops}/metabase:${MB_VERSION}"
PG_DIR=../postgres
own_db() { grep -qE '^COMPOSE_FILE=.*compose\.db\.yml' .env 2>/dev/null; }
# container_name in ../postgres/compose.yml, or in compose.db.yml when this stack runs its own database.
if own_db; then PG_CONTAINER=metabase-db; else PG_CONTAINER=${PG_CONTAINER:-postgres}; fi
GATE=UNKNOWN,LOW,MEDIUM,HIGH,CRITICAL
KEYS=(metabase_encryption_secret_key metabase_session_secret_key)

# Run a PostgreSQL client in the postgres container as role metabase over TCP (SCRAM): the password is read
# from the secret file mounted there, so it never appears on a command line or in this shell.
pg_metabase() {
  # shellcheck disable=SC2016  # expanded by the container's shell, not here
  docker exec -i "$PG_CONTAINER" sh -c \
    'PGPASSWORD="$(cat /run/secrets/metabase_db_password)" exec "$@" -h 127.0.0.1 -U metabase' pg_metabase "$@"
}

secrets() {
  mkdir -p secrets
  chmod 700 secrets
  local name file
  for name in "${KEYS[@]}"; do
    file="secrets/${name}"
    if [ -s "$file" ]; then
      echo "kept existing ${file}"
      continue
    fi
    # 40 alphanumeric characters; Metabase needs >= 16 for the encryption key.
    (umask 077 && openssl rand -base64 64 | tr -dc 'A-Za-z0-9' | cut -c1-40 > "$file")
    # The container runs as uid 2000 and must read it; the 0700 directory keeps other host users out.
    chmod 0444 "$file"
    echo "created ${file}"
  done
  echo "back up secrets/metabase_encryption_secret_key outside this host: without it, restored data sources cannot be decrypted"
}

check() {
  docker compose config --quiet
  hadolint image/metabase.dockerfile
  shellcheck image/docker-entrypoint.sh scripts/*.sh
  # Accepted exceptions only through .trivyignore.yaml (exact IDs, reason, expired_at).
  local ignore=()
  [ -f .trivyignore.yaml ] && ignore=(--ignorefile .trivyignore.yaml)
  echo "trivy gate: Dockerfile misconfigurations, secrets in this folder"
  trivy config --quiet ${ignore[@]+"${ignore[@]}"} --severity "$GATE" --exit-code 1 image/
  trivy fs --quiet --scanners secret --skip-dirs secrets,backups,reports --exit-code 1 .
  mkdir -p reports
  local report
  report="reports/trivy-metabase-${MB_VERSION}"
  trivy image --quiet --scanners vuln,secret --format json --output "${report}.json" "$MB_IMAGE"
  trivy convert --format table --output "${report}.txt" "${report}.json"
  # Zero tolerance: any vulnerability (any severity, fixed upstream or not) or secret fails.
  echo "trivy gate: ${MB_IMAGE}"
  trivy image --quiet --skip-db-update --scanners vuln,secret ${ignore[@]+"${ignore[@]}"} --severity "$GATE" \
    --exit-code 1 --format table "$MB_IMAGE"
}

build() {
  # The tag follows the upstream version, so a rebuild (monthly apk upgrade) reuses it. The image it replaces stays
  # on this host as <tag>-previous: the rollback target (README, Upgrade and rollback).
  if docker image inspect "$MB_IMAGE" >/dev/null 2>&1; then
    docker tag "$MB_IMAGE" "${MB_IMAGE}-previous"
    echo "kept current ${MB_IMAGE} as ${MB_IMAGE}-previous"
  fi
  docker compose build --pull
  check
}

up() {
  local name
  for name in "${KEYS[@]}"; do
    [ -s "secrets/${name}" ] || { echo "secrets/${name} missing: run $0 secrets" >&2; exit 1; }
  done
  check
  scripts/check-postgres.sh
  docker compose up -d --wait --wait-timeout 600
  echo "$(date -u +%FT%TZ) METABASE_VERSION=${MB_VERSION} metabase=$(docker image inspect -f '{{.Id}}' "$MB_IMAGE")" >> .deploy-history
  status
}

down() {
  docker compose down
}

status() {
  docker compose ps
  curl -fsS "http://${BIND:-127.0.0.1}:${PORT:-3000}/api/health"
  echo
}

backup() {
  mkdir -p backups
  chmod 700 backups
  local file
  file="backups/metabase-$(date +%Y%m%d-%H%M%S)-${MB_VERSION}.dump"
  (umask 077 && pg_metabase pg_dump -d metabase -Fc > "$file")
  # A dump that pg_restore cannot list is not a backup.
  docker exec -i "$PG_CONTAINER" pg_restore --list < "$file" > /dev/null
  echo "backup written and readable: ${file} ($(du -h "$file" | cut -f1))"
}

restore() {
  local file=${1:-}
  [ -f "$file" ] || { echo "usage: $0 restore <file>.dump" >&2; exit 2; }
  docker exec -i "$PG_CONTAINER" pg_restore --list < "$file" > /dev/null
  echo "This DROPS database metabase in the PostgreSQL container $PG_CONTAINER and loads ${file}."
  echo "METABASE_VERSION in .env must be the version the dump was taken with (in its file name), and"
  echo "secrets/metabase_encryption_secret_key the key in use when it was taken."
  read -r -p "Type 'restore' to continue: " answer
  [ "$answer" = restore ] || { echo "aborted"; exit 1; }
  docker compose stop metabase
  # Dropping needs the superuser (password from its secret inside the container); provision.sh then recreates the
  # empty database with its owner and grants, exactly as on a new host.
  # shellcheck disable=SC2016  # expanded by the container's shell
  docker exec "$PG_CONTAINER" sh -c \
    'PGPASSWORD="$(cat /run/secrets/postgres_superuser_password)" exec dropdb -U "$POSTGRES_USER" --if-exists --force metabase'
  if own_db; then
    docker exec "$PG_CONTAINER" /docker-entrypoint-initdb.d/provision.sh
  else
    (cd "$PG_DIR" && scripts/provision.sh apply)
  fi
  pg_metabase pg_restore -d metabase --no-owner --no-privileges --exit-on-error < "$file"
  docker compose up -d --wait --wait-timeout 600 metabase
  status
}

case "${1:-}" in
  secrets | check | build | up | down | status | backup) "$1" ;;
  restore) restore "${2:-}" ;;
  *)
    echo "usage: $0 secrets|check|build|up|down|status|backup|restore FILE" >&2
    exit 2
    ;;
esac
