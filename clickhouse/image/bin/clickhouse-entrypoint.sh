#!/bin/bash
# Replaces the upstream entrypoint, which writes the password in clear text into /etc/clickhouse-server/users.d.
# Here the server only ever sees the SHA-256 of the admin password.
set -euo pipefail

secret=/run/secrets/ch_admin_password
fail() { echo "clickhouse-entrypoint: $*" >&2; exit 1; }

[ -s "$secret" ] && [ -r "$secret" ] || fail "secret $secret is missing, empty or unreadable by uid $(id -u)"
pw=$(<"$secret")
[ "${#pw}" -ge 16 ] || fail "secret $secret must be at least 16 characters"
[ -w /var/lib/clickhouse ] || fail "/var/lib/clickhouse is not writable by uid $(id -u)"

hash=$(printf '%s' "$pw" | sha256sum)
export CH_ADMIN_PASSWORD_SHA256="${hash%% *}"
unset pw hash

# One process: docker's restart policy replaces ClickHouse's own watchdog.
export CLICKHOUSE_WATCHDOG_ENABLE=0
cd /var/lib/clickhouse
exec clickhouse-server --config-file=/etc/clickhouse-server/config.xml "$@"
