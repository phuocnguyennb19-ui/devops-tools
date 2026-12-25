#!/bin/sh
# Entrypoint for the non-root Metabase image. Replaces upstream run_metabase.sh, which needs bash
# and root (it creates the user and drops privileges with su). Keeps its *_FILE secret support and
# JVM flags, so Metabase runs as PID 1 and receives SIGTERM directly.
set -eu

# usage: file_env VAR  -> if VAR_FILE is set, export VAR with the file's content.
# Only called with the fixed names below, so the eval never sees outside input.
file_env() {
  var=$1
  file_var="${var}_FILE"
  eval "value=\${${var}:-}"
  eval "file=\${${file_var}:-}"
  if [ -n "$value" ] && [ -n "$file" ]; then
    echo "error: both $var and $file_var are set (they are exclusive)" >&2
    exit 1
  fi
  if [ -n "$file" ]; then
    value=$(cat "$file")
    export "$var=$value"
  fi
  unset "$file_var"
}

for var in MB_DB_USER MB_DB_PASS MB_DB_CONNECTION_URI MB_ENCRYPTION_SECRET_KEY MB_SESSION_SECRET_KEY \
  MB_EMAIL_SMTP_USERNAME MB_EMAIL_SMTP_PASSWORD MB_LDAP_BIND_DN MB_LDAP_PASSWORD; do
  file_env "$var"
done

# MB_PLUGINS_DIR is a tmpfs in compose (read-only root filesystem): Metabase extracts its bundled
# drivers there on every start, and the extra drivers baked into the image are copied next to them.
find /app/plugins -maxdepth 1 -name '*.jar' -exec cp {} "$MB_PLUGINS_DIR"/ \;

JAVA_OPTS="${JAVA_OPTS:-} -XX:+IgnoreUnrecognizedVMOptions -Dfile.encoding=UTF-8"
JAVA_OPTS="$JAVA_OPTS -Dlogfile.path=/tmp/log -XX:+CrashOnOutOfMemoryError -server"
JAVA_OPTS="$JAVA_OPTS --add-opens java.base/java.nio=ALL-UNNAMED --enable-native-access=ALL-UNNAMED"
# Upstream mitigation for CVE-2026-114938 (run_metabase.sh of v0.65.9.1).
JAVA_OPTS="$JAVA_OPTS -XX:-UseBASE64Intrinsics"
if [ -n "${JAVA_TIMEZONE:-}" ]; then
  JAVA_OPTS="$JAVA_OPTS -Duser.timezone=$JAVA_TIMEZONE"
fi

# JAVA_OPTS is a list of flags: word splitting is intended.
# shellcheck disable=SC2086
exec java $JAVA_OPTS -jar /app/metabase.jar "$@"
