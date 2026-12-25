#!/bin/bash
# Writes the runtime config (secrets included) to a tmpfs, then starts Dashboards.
set -euo pipefail
home=/usr/share/opensearch-dashboards
conf=/run/dashboards/opensearch_dashboards.yml

fail() { echo "dashboards-entrypoint: $*" >&2; exit 1; }
for s in os_dashboards_password os_dashboards_cookie_key os_ca_crt; do
  [ -s "/run/secrets/$s" ] && [ -r "/run/secrets/$s" ] || fail "secret $s is missing, empty or unreadable"
done
secure="${DASHBOARDS_COOKIE_SECURE:-false}"
[[ "$secure" =~ ^(true|false)$ ]] || fail "DASHBOARDS_COOKIE_SECURE must be true or false"

umask 077
rm -f "$conf"
{
  cat "$home/config/opensearch_dashboards.yml"
  printf 'opensearch.password: "%s"\n' "$(</run/secrets/os_dashboards_password)"
  printf 'opensearch_security.cookie.password: "%s"\n' "$(</run/secrets/os_dashboards_cookie_key)"
  printf 'opensearch_security.cookie.secure: %s\n' "$secure"
} >"$conf"
exec "$home/bin/opensearch-dashboards" -c "$conf" "$@"
