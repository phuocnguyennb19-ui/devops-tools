#!/bin/sh
# Healthy = the server answers PING after AUTH as the admin user (independent of the application ACL rules).
# While the dataset is still loading Valkey replies with a LOADING error instead of PONG, so the container
# stays "starting" until the data is in memory.
set -eu

VALKEYCLI_AUTH=$(cat "${VALKEY_ADMIN_PASSWORD_FILE:-/run/secrets/valkey_admin_password}")
export VALKEYCLI_AUTH

[ "$(valkey-cli -h 127.0.0.1 -p "${VALKEY_PORT:-7001}" --user admin --no-auth-warning ping)" = "PONG" ]
