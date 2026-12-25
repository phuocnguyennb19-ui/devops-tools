#!/usr/bin/env bash
# Operate the PeerDB stack on its VM. Run from anywhere; uses this folder's .env.
#   secrets       create the files in secrets/ that are missing (never overwrites an existing one)
#   check         render compose, lint, Trivy gate on all five images; reports in reports/
#   build         build the images for a new STACK_REVISION (refuses to rebuild an existing tag), then check
#   up            check, start or update the stack, wait until healthy, record the release in .deploy-history
#   down          stop and remove the containers (secrets and the databases in ../postgres are kept)
#   status        container state, flow-api version, UI and SQL interface reachability
#   backup        pg_dump of the peerdb, temporal and temporal_visibility databases into backups/<time>/
#   restore DIR   replace the three databases with a backup from backups/ (asks for confirmation)
set -euo pipefail

cd "$(dirname "$0")/.."
[ -f .env ] || { echo ".env missing: copy .env.example and fill it in" >&2; exit 1; }

env_value() { sed -n "s/^$1=//p" .env | tail -n1; }
REGISTRY=$(env_value IMAGE_REGISTRY)
PEERDB_VERSION=$(env_value PEERDB_VERSION)
TEMPORAL_VERSION=$(env_value TEMPORAL_VERSION)
REVISION=$(env_value STACK_REVISION)
ENC_KEY_ID=$(env_value PEERDB_CURRENT_ENC_KEY_ID)
BIND=$(env_value LOCAL_BIND)
UI_PORT=$(env_value PEERDB_UI_PORT)
SQL_PORT=$(env_value PEERDB_SERVER_PORT)
IMAGES=(
  "${REGISTRY}/peerdb-flow:${PEERDB_VERSION}-r${REVISION}"
  "${REGISTRY}/peerdb-server:${PEERDB_VERSION}-r${REVISION}"
  "${REGISTRY}/peerdb-ui:${PEERDB_VERSION}-r${REVISION}"
  "${REGISTRY}/peerdb-temporal:${TEMPORAL_VERSION}-r${REVISION}"
)
SECRETS=(peerdb_password nextauth_secret peerdb_enc_keys)
# Database passwords: owned by the shared PostgreSQL stack, created by ../postgres/scripts/provision.sh.
DB_SECRETS=(../postgres/secrets/peerdb_catalog_password ../postgres/secrets/temporal_db_password)
# Container of the shared PostgreSQL (container_name in ../postgres/compose.yml).
PG_CONTAINER=postgres
# Own database instead (compose.db.yml, scripts/init.sh --own-db).
own_db() { grep -qE '^COMPOSE_FILE=.*compose\.db\.yml' .env 2>/dev/null; }
if own_db; then
  DB_SECRETS=(secrets/postgres_superuser_password secrets/peerdb_catalog_password secrets/temporal_db_password
    secrets/postgres_exporter_password)
  PG_CONTAINER=peerdb-db
fi
DATABASES=(peerdb temporal temporal_visibility)
# Every service that writes to the databases: stopped during a restore.
APP_SERVICES=(peerdb-ui peerdb-server flow-api flow-worker flow-snapshot-worker temporal-namespace temporal)
GATE=UNKNOWN,LOW,MEDIUM,HIGH,CRITICAL

# Run a PostgreSQL client in the shared PostgreSQL container as its superuser. Socket auth is SCRAM, so
# the password is read from the secret file there: it never appears on a command line or in this shell.
db_exec() {
  # shellcheck disable=SC2016  # expanded by the container's shell, not here
  docker exec -i "$PG_CONTAINER" sh -c \
    'PGUSER="$POSTGRES_USER" PGPASSWORD="$(cat /run/secrets/postgres_superuser_password)" exec "$@"' db_exec "$@"
}

# The shared PostgreSQL must be up and provisioned before anything here starts.
require_database() {
  local name
  for name in "${DB_SECRETS[@]}"; do
    [ -s "$name" ] && continue
    if own_db; then
      echo "${name} missing: run scripts/init.sh --own-db" >&2
    else
      echo "${name} missing: run ../postgres/scripts/provision.sh secrets, then apply" >&2
    fi
    exit 1
  done
  if own_db; then
    docker compose up -d --wait peerdb-db
    return
  fi
  [ "$(docker inspect -f '{{.State.Health.Status}}' "$PG_CONTAINER" 2>/dev/null)" = healthy ] || {
    echo "container ${PG_CONTAINER} is not healthy: start ../postgres first" >&2
    exit 1
  }
}

# True when secrets/<name> does not exist yet; existing secrets are never overwritten.
missing_secret() {
  if [ -s "secrets/$1" ]; then
    echo "kept existing secrets/$1"
    return 1
  fi
}

secrets() {
  mkdir -p secrets
  chmod 700 secrets
  local name file
  for name in peerdb_password nextauth_secret; do
    file="secrets/${name}"
    missing_secret "$name" || continue
    # 40 alphanumeric characters: no quoting issues in connection strings.
    openssl rand -base64 64 | tr -dc 'A-Za-z0-9' | cut -c1-40 > "$file"
    # World-readable file inside a 0700 directory: the containers read it as uid 1000.
    chmod 444 "$file"
    echo "created ${file}"
  done
  file=secrets/peerdb_enc_keys
  if missing_secret peerdb_enc_keys; then
    # AES-256-GCM key list; the id must equal PEERDB_CURRENT_ENC_KEY_ID in .env.
    printf '[{"id":"%s","value":"%s"}]' "${ENC_KEY_ID:-key1}" "$(openssl rand -base64 32)" > "$file"
    chmod 444 "$file"
    echo "created ${file}"
  fi
  echo "back up secrets/peerdb_enc_keys outside this VM: without it, restored peers cannot be decrypted"
}

check() {
  docker compose config --quiet
  hadolint image/*.dockerfile
  shellcheck image/file-env.sh image/temporal-run.sh scripts/deploy.sh
  # Accepted exceptions only through .trivyignore.yaml (exact IDs, reason, expired_at).
  local ignore=()
  [ -f .trivyignore.yaml ] && ignore=(--ignorefile .trivyignore.yaml)
  echo "trivy gate: Dockerfile misconfigurations, secrets in this folder"
  trivy config --quiet ${ignore[@]+"${ignore[@]}"} --severity "$GATE" --exit-code 1 image/
  trivy fs --quiet --scanners secret --skip-dirs secrets,backups,reports --exit-code 1 .
  mkdir -p reports
  local image report
  for image in "${IMAGES[@]}"; do
    report="reports/trivy-$(basename "${image%%:*}")-${image##*:}"
    trivy image --quiet --scanners vuln,secret --format json --output "${report}.json" "$image"
    trivy convert --format table --output "${report}.txt" "${report}.json"
    # Zero tolerance: any vulnerability (any severity, fixed upstream or not) or secret fails,
    # except the exact IDs accepted in .trivyignore.yaml.
    echo "trivy gate: ${image}"
    trivy image --quiet --skip-db-update --scanners vuln,secret ${ignore[@]+"${ignore[@]}"} --severity "$GATE" \
      --exit-code 1 --format table "$image"
  done
}

build() {
  local image
  for image in "${IMAGES[@]}"; do
    if docker image inspect "$image" >/dev/null 2>&1; then
      echo "${image} already exists: tags are immutable, bump STACK_REVISION in .env" >&2
      exit 1
    fi
  done
  docker compose build --pull
  check
}

up() {
  local name
  for name in "${SECRETS[@]}"; do
    [ -s "secrets/${name}" ] || { echo "secrets/${name} missing: run $0 secrets" >&2; exit 1; }
  done
  require_database
  check
  docker compose up -d --wait --wait-timeout 900
  echo "$(date -u +%FT%TZ) PEERDB_VERSION=${PEERDB_VERSION} TEMPORAL_VERSION=${TEMPORAL_VERSION} STACK_REVISION=${REVISION}" >> .deploy-history
  status
}

down() {
  docker compose down
}

status() {
  docker compose ps -a
  echo "flow-api: $(docker compose exec -T flow-api wget -qO- http://127.0.0.1:8113/v1/version)"
  curl -fsS -o /dev/null -w "ui: HTTP %{http_code}\n" "http://${BIND:-127.0.0.1}:${UI_PORT:-3000}/favicon.ico"
  docker compose exec -T peerdb-server pg_isready -h 127.0.0.1 -p 9900
  echo "SQL interface published on ${BIND:-127.0.0.1}:${SQL_PORT:-9900}"
}

backup() {
  mkdir -p backups
  chmod 700 backups
  local dir db
  require_database
  dir="backups/peerdb-$(date +%Y%m%d-%H%M%S)-${PEERDB_VERSION}-temporal-${TEMPORAL_VERSION}"
  mkdir -m 700 "$dir"
  for db in "${DATABASES[@]}"; do
    db_exec pg_dump -d "$db" -Fc > "${dir}/${db}.dump"
    # A dump that pg_restore cannot list is not a backup.
    db_exec pg_restore --list < "${dir}/${db}.dump" > /dev/null
  done
  chmod 600 "${dir}"/*
  echo "backup written and readable: ${dir} ($(du -sh "$dir" | cut -f1))"
}

restore() {
  local dir=${1:-} db owner
  [ -d "$dir" ] && [ -f "${dir}/peerdb.dump" ] || { echo "usage: $0 restore backups/<dir>" >&2; exit 2; }
  require_database
  for db in "${DATABASES[@]}"; do
    db_exec pg_restore --list < "${dir}/${db}.dump" > /dev/null
  done
  echo "This DROPS the peerdb, temporal and temporal_visibility databases and loads ${dir}."
  echo "PEERDB_VERSION and TEMPORAL_VERSION in .env must be the versions in the directory name,"
  echo "and secrets/peerdb_enc_keys must hold the key in use when the backup was taken."
  echo "Mirrors resume from the restored state: check them afterwards (README, Backup and restore)."
  read -r -p "Type 'restore' to continue: " answer
  [ "$answer" = restore ] || { echo "aborted"; exit 1; }
  docker compose stop "${APP_SERVICES[@]}"
  for db in "${DATABASES[@]}"; do
    owner=temporal
    [ "$db" = peerdb ] && owner=peerdb
    db_exec dropdb --if-exists "$db"
    db_exec createdb -O "$owner" "$db"
    db_exec psql -v ON_ERROR_STOP=1 -q -c "REVOKE ALL ON DATABASE ${db} FROM PUBLIC;"
    db_exec pg_restore -d "$db" --no-owner --role="$owner" --exit-on-error < "${dir}/${db}.dump"
  done
  docker compose up -d --wait --wait-timeout 900
  status
}

case "${1:-}" in
  secrets | check | build | up | down | status | backup) "$1" ;;
  restore) restore "${2:-}" ;;
  *)
    echo "usage: $0 secrets|check|build|up|down|status|backup|restore DIR" >&2
    exit 2
    ;;
esac
