#!/usr/bin/env bash
# Production deploy of the monitoring stack on the VM, run from the repo root by the operator.
#
#   scripts/deploy.sh check      preflight: tools, .env, secrets (owner/mode), placeholders, networks
#   scripts/deploy.sh build      build MONITOR_TAG, validate configs inside the images, rule tests,
#                                CVE gate (trivy, if installed)
#   scripts/deploy.sh up         record the running tag, `up -d --wait`, smoke test
#   scripts/deploy.sh status     containers, health and Prometheus target health
#   scripts/deploy.sh rollback   set MONITOR_TAG back to the recorded previous tag, `up -d --wait`
#
# Never prints secret values: secrets are checked by existence, owner and mode only.
set -euo pipefail

cd "$(dirname "$0")/.."
HISTORY=.deploy-history          # one "<utc time> <tag>" line per successful deploy
WAIT_TIMEOUT=${WAIT_TIMEOUT:-300}

log()  { printf '\033[1m==> %s\033[0m\n' "$*"; }
fail() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }

env_value() {  # value of one key from .env, without sourcing the file
  sed -n "s/^$1=//p" .env | tail -n 1
}

running_tag() {
  docker inspect prometheus --format '{{.Config.Image}}' 2>/dev/null | sed 's/.*://'
}

# secret file -> required owner uid (the container user that reads it)
SECRETS=(
  "secrets/grafana_admin_password:472"
  "secrets/grafana_secret_key:472"
  "secrets/alertmanager_telegram_token:65534"
)

cmd_check() {
  log "tools"
  docker compose version --short | awk -F. '($1>2)||($1==2&&$2>=20){ok=1} END{exit !ok}' \
    || fail "docker compose >= 2.20 is required (compose include)"

  log ".env"
  [ -f .env ] || fail ".env missing: cp .env.example .env and edit it"
  docker compose config --quiet || fail "compose render failed (required variables are marked :? in compose files)"
  case "$(env_value GRAFANA_ROOT_URL)" in *example.com*) fail "GRAFANA_ROOT_URL is still the example domain";; esac

  [[ "$(env_value TELEGRAM_CHAT_ID)" =~ ^-?[0-9]+$ ]] || fail "TELEGRAM_CHAT_ID in .env must be a Telegram chat id"

  # Owned by ../postgres (mode 0444 in a 0700 folder), so only its existence is checked here.
  [ -s ../postgres/secrets/postgres_exporter_password ] || fail "../postgres/secrets/postgres_exporter_password missing (README: Setup, step 3)"
  for f in $(env_value COMPOSE_FILE | tr ':' ' '); do
    case "$f" in exporters/db/*.yml) ;; *) continue ;; esac
    tool=$(basename "$f" .yml)
    [ -s "../$tool/secrets/postgres_exporter_password" ] \
      || fail "../$tool/secrets/postgres_exporter_password missing (run scripts/init.sh --own-db in ../$tool)"
    docker network inspect "${tool}_db" >/dev/null 2>&1 || fail "network ${tool}_db missing: start ../$tool first"
  done
  log "secrets (existence, owner, mode)"
  for entry in "${SECRETS[@]}"; do
    f=${entry%%:*}; uid=${entry##*:}
    [ -s "$f" ] || fail "$f missing or empty (README: Secrets)"
    [ "$(stat -c %u "$f")" = "$uid" ] || fail "$f must be owned by uid $uid (sudo chown $uid $f)"
    [ "$(stat -c %a "$f")" = "400" ] || fail "$f must be mode 0400 (sudo chmod 0400 $f)"
  done

  log "host"
  docker network inspect devops-net >/dev/null 2>&1 \
    || fail "devops-net network missing: docker network create devops-net"
  [ -e /run/containerd/containerd.sock ] || fail "/run/containerd/containerd.sock missing (cAdvisor needs it)"
  free_gb=$(df -BG --output=avail /var/lib/docker | tail -n 1 | tr -dc 0-9)
  [ "$free_gb" -ge 20 ] || fail "only ${free_gb}G free under /var/lib/docker (need >= 20G)"
  log "preflight OK"
}

cmd_build() {
  tag=$(env_value MONITOR_TAG)
  [ -n "$tag" ] || fail "MONITOR_TAG not set in .env"
  if docker image inspect "monitor-lite/prometheus:$tag" >/dev/null 2>&1 && [ "$tag" = "$(running_tag)" ]; then
    fail "MONITOR_TAG $tag is the running release: bump it so rollback keeps the old images"
  fi

  log "build $tag"
  docker compose build --pull

  log "validate configs inside the images (offline)"
  docker run --rm --network none --entrypoint /bin/promtool "monitor-lite/prometheus:$tag" check config /etc/prometheus/prometheus.yml
  docker run --rm --network none -e TELEGRAM_CHAT_ID=-1 -e ALERTMANAGER_CONF_DIR=/tmp "monitor-lite/alertmanager:$tag" check
  docker run --rm --network none "monitor-lite/loki:$tag" -config.file=/etc/loki/loki.yml -verify-config
  docker run --rm --network none -e MONITOR_HOST=x "monitor-lite/alloy:$tag" validate /etc/alloy/config.alloy
  docker run --rm --network none -v "$PWD":/w:ro -w /w/tests/prometheus --entrypoint /bin/promtool \
    "monitor-lite/prometheus:$tag" test rules resources_test.yml

  if command -v trivy >/dev/null; then
    log "CVE gate: HIGH/CRITICAL with a fix, minus .trivyignore.yaml"
    # By image, not by service: the exporters of exporters/db/ share the postgres-exporter image.
    for img in $(docker compose config --images | sort -u); do
      trivy image -q --scanners vuln --severity HIGH,CRITICAL --ignore-unfixed --exit-code 1 \
        --ignorefile .trivyignore.yaml "$img" || fail "$img has fixable HIGH/CRITICAL CVEs"
    done
  else
    log "trivy not installed: CVE gate skipped (run the README trivy loop before deploying)"
  fi
  log "build OK: monitor-lite/*:$tag"
}

smoke() {
  log "smoke test"
  for _ in $(seq 1 20); do
    targets=$(curl -fsS http://127.0.0.1:9090/api/v1/targets?state=active || true)
    if [ -n "$targets" ] && ! grep -q '"health":"unknown"' <<<"$targets"; then break; fi
    sleep 6
  done
  down=$(grep -o '"job":"[^"]*"\|"health":"[a-z]*"' <<<"$targets" | paste - - | grep -v '"health":"up"' || true)
  [ -z "$down" ] || { printf '%s\n' "$down" >&2; fail "Prometheus targets not up (see above)"; }
  log "all Prometheus targets up"
}

cmd_up() {
  tag=$(env_value MONITOR_TAG)
  prev=$(running_tag || true)
  log "deploy $tag (running: ${prev:-none})"
  docker compose up -d --remove-orphans --wait --wait-timeout "$WAIT_TIMEOUT" \
    || fail "services not healthy within ${WAIT_TIMEOUT}s: inspect with '$0 status', roll back with '$0 rollback'"
  smoke
  [ -z "$prev" ] || [ "$prev" = "$tag" ] || echo "$(date -u +%FT%TZ) $prev" >> "$HISTORY"
  echo "$(date -u +%FT%TZ) $tag" >> "$HISTORY"
  log "deployed $tag"
}

cmd_status() {
  docker compose ps --format 'table {{.Service}}\t{{.Image}}\t{{.Status}}'
  smoke || true
}

cmd_rollback() {
  current=$(env_value MONITOR_TAG)
  prev=$(awk -v cur="$current" '$2 != cur {t=$2} END{print t}' "$HISTORY" 2>/dev/null || true)
  [ -n "$prev" ] || fail "no previous tag in $HISTORY"
  docker image inspect "monitor-lite/prometheus:$prev" >/dev/null 2>&1 || fail "images for $prev are no longer on this host"
  log "rollback $current -> $prev"
  sed -i "s/^MONITOR_TAG=.*/MONITOR_TAG=$prev/" .env
  docker compose up -d --remove-orphans --wait --wait-timeout "$WAIT_TIMEOUT"
  smoke
  echo "$(date -u +%FT%TZ) $prev" >> "$HISTORY"
  log "rolled back to $prev"
}

case "${1:-}" in
  check) cmd_check ;;
  build) cmd_build ;;
  up) cmd_up ;;
  status) cmd_status ;;
  rollback) cmd_rollback ;;
  *) sed -n '2,10p' "$0"; exit 2 ;;
esac
