#!/usr/bin/env bash
# First-time setup of the monitoring stack: .env from .env.example and the secrets in secrets/.
# Never overwrites an existing file; never prints a secret value.
#   Owner: compose bind-mounts keep host owner/mode, so the files must belong to the container uid (README
#   "Setup" step 5). Run as root to chown here; otherwise the sudo commands are printed.
set -euo pipefail
cd "$(dirname "$0")/.."

log() { printf 'init: %s\n' "$*" >&2; }
# --own-db TOOL...: also scrape the own PostgreSQL of these stacks (exporters/db/<tool>.yml).
own_db=()
case "${1:-}" in
  "") ;;
  --own-db) shift; own_db=("$@"); [ $# -gt 0 ] || { echo "usage: $0 [--own-db TOOL...]" >&2; exit 2; } ;;
  *) echo "usage: $0 [--own-db TOOL...]" >&2; exit 2 ;;
esac
for tool in ${own_db[@]+"${own_db[@]}"}; do
  [[ "$tool" =~ ^[a-z0-9-]+$ && -f "exporters/db/$tool.yml" ]] \
    || { log "ERROR: no exporter for '$tool' (see exporters/db/)"; exit 2; }
done
command -v openssl >/dev/null || { log "ERROR: openssl is required"; exit 1; }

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

for tool in ${own_db[@]+"${own_db[@]}"}; do
  file="exporters/db/$tool.yml"
  files=$(sed -n 's/^COMPOSE_FILE=//p' .env | tail -n 1)
  case ":$files:" in *":$file:"*) log "$file already in COMPOSE_FILE, kept"; continue ;; esac
  if [ -n "$files" ]; then
    updated=$(sed "s|^COMPOSE_FILE=.*|COMPOSE_FILE=$files:$file|" .env)
    printf '%s\n' "$updated" > .env
  else
    printf '\n# Exporters of own databases (exporters/db/). Remove a file from the list to stop scraping it.\nCOMPOSE_FILE=compose.yml:%s\n' "$file" >> .env
  fi
  log "$file added to COMPOSE_FILE in .env"
done

mkdir -p secrets && chmod 700 secrets

new_secret() { # new_secret <file> <openssl rand -base64 bytes>
  if [ -s "$1" ]; then
    log "$1 exists, kept"
  else
    (umask 077 && openssl rand -base64 "$2" | tr -d '\n' > "$1")
    log "$1 created"
  fi
}
# Cannot be generated: Telegram's @BotFather issues it.
f=secrets/alertmanager_telegram_token
[ -e "$f" ] || { (umask 077 && : > "$f"); log "$f created EMPTY: paste the Telegram bot token, set TELEGRAM_CHAT_ID in .env"; }
new_secret secrets/grafana_admin_password 24
new_secret secrets/grafana_secret_key 32   # never change after Grafana's first start

# file:uid of the container user that reads it
owners=("secrets/alertmanager_telegram_token:65534" "secrets/grafana_admin_password:472" "secrets/grafana_secret_key:472")
for entry in "${owners[@]}"; do
  f=${entry%%:*}; uid=${entry##*:}
  [ -s "$f" ] || continue
  if [ "$(id -u)" = 0 ]; then
    chown "$uid" "$f" && chmod 0400 "$f"
  else
    log "run: sudo chown $uid $f && sudo chmod 0400 $f"
  fi
done

[ -s ../postgres/secrets/postgres_exporter_password ] \
  || log "../postgres/secrets/postgres_exporter_password missing: set up ../postgres first (bundle it next to this folder)"
log "review .env: MONITOR_TAG, MONITOR_HOST, GRAFANA_ROOT_URL, targets; then scripts/deploy.sh check (README)"
