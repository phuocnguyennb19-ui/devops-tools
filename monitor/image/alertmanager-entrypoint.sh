#!/bin/sh
# Writes alertmanager.yml with TELEGRAM_CHAT_ID to a tmpfs, then starts Alertmanager. Refuses to start without a
# chat id: an Alertmanager that silently sends nothing is worse than a container that is visibly down.
#   check   only validate the resulting config (amtool), for scripts/deploy.sh build
set -eu

conf=${ALERTMANAGER_CONF_DIR:-/run/alertmanager}/alertmanager.yml

case "${TELEGRAM_CHAT_ID:-}" in
  "" | - | *[!0-9-]* | ?*-*)
    echo "alertmanager-entrypoint: TELEGRAM_CHAT_ID must be a number such as -1001234567890 (set it in .env)" >&2
    exit 1
    ;;
esac
sed "s/__TELEGRAM_CHAT_ID__/${TELEGRAM_CHAT_ID}/" /etc/alertmanager/alertmanager.yml > "$conf"

if [ "${1:-}" = check ]; then
  exec /bin/amtool check-config "$conf"
fi
if [ ! -s /run/secrets/alertmanager_telegram_token ]; then
  echo "alertmanager-entrypoint: secrets/alertmanager_telegram_token is missing or empty (Telegram bot token)" >&2
  exit 1
fi
exec /bin/alertmanager --config.file="$conf" "$@"
