#!/bin/sh
# Builds the ACL users from Docker secrets, then starts valkey-server. Least privilege per client:
#   default  applications (password-only AUTH): VALKEY_APP_ACL_RULES, default = data commands without
#            @dangerous (admin, FLUSHALL/FLUSHDB, KEYS, SORT, MIGRATE/RESTORE, ...) but with INFO
#   admin    operators, healthcheck, scripts/backup.sh and restore.sh: every command
#   redisinsight  RedisInsight: REDISINSIGHT_ACL_RULES, default = like default plus read-only admin views
# Only SHA-256 hashes of the passwords are written, to a tmpfs include: no password shows in ps,
# /proc/<pid>/cmdline, docker inspect, ACL LIST or CONFIG GET.
# The upstream docker-entrypoint.sh still runs last: it sets umask 0077.
set -euf

acl_conf=/run/valkey/acl.conf

fail() {
  echo "valkey-entrypoint: $*" >&2
  exit 1
}

read_password() {
  [ -s "$1" ] || fail "secret $1 is missing or empty"
  [ -r "$1" ] || fail "secret $1 is not readable by uid $(id -u)"
  pw=$(cat "$1")
  case "$pw" in
    *[!A-Za-z0-9_.+/=-]*) fail "secret $1 must contain only [A-Za-z0-9_.+/=-] (openssl rand -base64 32)" ;;
  esac
  [ "${#pw}" -ge 16 ] || fail "secret $1 must be at least 16 characters"
  printf '%s' "$pw"
}

sha256_hex() {
  printf '%s' "$1" | sha256sum | cut -d' ' -f1
}

# Rules from the environment may only grant commands, keys and channels. Passwords, on/off, nopass and
# reset are set here, so a rule string cannot add a password or a passwordless login. Tokens are re-joined
# with single spaces, so a newline cannot inject another config directive.
clean_rules() {
  out=""
  for token in $2; do
    case "$token" in
      [+-]@[a-z]* | [+-][A-Za-z_]*) ;;
      '~'* | '%R~'* | '%W~'* | '%RW~'* | '&'*) ;;
      allkeys | allchannels | allcommands | nocommands | resetkeys | resetchannels) ;;
      *) fail "$1: rule '$token' is not allowed (only +cmd -cmd +@cat -@cat ~keys %R~ %W~ &channels)" ;;
    esac
    out="$out $token"
  done
  [ -n "$out" ] || fail "$1 is empty"
  printf '%s' "${out# }"
}

app_pw=$(read_password "${VALKEY_PASSWORD_FILE:-/run/secrets/valkey_password}")
admin_pw=$(read_password "${VALKEY_ADMIN_PASSWORD_FILE:-/run/secrets/valkey_admin_password}")
insight_pw=$(read_password "${VALKEY_INSIGHT_PASSWORD_FILE:-/run/secrets/valkey_insight_password}")

app_hash=$(sha256_hex "$app_pw")
admin_hash=$(sha256_hex "$admin_pw")
insight_hash=$(sha256_hex "$insight_pw")
unset app_pw admin_pw insight_pw pw
[ "$app_hash" != "$admin_hash" ] && [ "$app_hash" != "$insight_hash" ] && [ "$admin_hash" != "$insight_hash" ] \
  || fail "valkey_password, valkey_admin_password and valkey_insight_password must all differ"

app_rules=$(clean_rules VALKEY_APP_ACL_RULES "${VALKEY_APP_ACL_RULES:-~* &* +@all -@dangerous +info}")
insight_rules=$(clean_rules REDISINSIGHT_ACL_RULES \
  "${REDISINSIGHT_ACL_RULES:-~* &* +@all -@dangerous +info +config|get +slowlog|get +client|list}")

port=${VALKEY_PORT:-7001}
case "$port" in
  '' | *[!0-9]* | 0* | ??????*) fail "VALKEY_PORT '$port' is not a port number" ;;
esac
# The container runs as uid 999 without capabilities.
[ "$port" -ge 1024 ] && [ "$port" -le 65535 ] || fail "VALKEY_PORT must be between 1024 and 65535"

umask 077
{
  echo "user default reset on #$app_hash $app_rules"
  echo "user admin reset on #$admin_hash ~* &* +@all"
  echo "user redisinsight reset on #$insight_hash $insight_rules"
} > "$acl_conf"

exec docker-entrypoint.sh valkey-server /usr/local/etc/valkey/valkey.conf \
  --include "$acl_conf" \
  --port "$port" \
  --maxmemory "${VALKEY_MAXMEMORY:?VALKEY_MAXMEMORY is required}" \
  --maxmemory-policy "${VALKEY_MAXMEMORY_POLICY:-noeviction}" \
  --loglevel "${VALKEY_LOGLEVEL:-notice}" \
  "$@"
