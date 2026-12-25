#!/bin/bash
# Writes the runtime kibana.yml to a tmpfs (KBN_PATH_CONF) with the secret settings read from Docker secrets, then
# starts Kibana through the image's kibana-docker (which turns the non-secret SERVER_* / LOGGING_* variables from
# compose into settings). Secrets are never put in the environment or on a command line.
# The three encryption keys are derived from one secret, one key per purpose, so they differ from each other:
#   xpack.security.encryptionKey               session cookies
#   xpack.encryptedSavedObjects.encryptionKey  encrypted saved objects (connectors, rules...); changing it makes
#                                              existing encrypted objects unreadable
#   xpack.reporting.encryptionKey              report jobs
set -euo pipefail

src_conf=/usr/share/kibana/config
conf=/run/kibana/config

fail() {
  echo "kibana-entrypoint: $*" >&2
  exit 1
}

read_secret() {
  local file=$1 min=$2 value
  [ -s "$file" ] || fail "secret $file is missing or empty"
  [ -r "$file" ] || fail "secret $file is not readable by uid $(id -u)"
  value=$(<"$file")
  [[ "$value" =~ ^[A-Za-z0-9_.+/=-]+$ ]] || fail "secret $file must contain only [A-Za-z0-9_.+/=-] (openssl rand -base64 32)"
  [ "${#value}" -ge "$min" ] || fail "secret $file must be at least $min characters"
  printf '%s' "$value"
}

derive_key() {
  printf '%s:%s' "$1" "$2" | sha256sum | cut -d' ' -f1
}

es_pw=$(read_secret "${ES_KIBANA_PASSWORD_FILE:-/run/secrets/es_kibana_password}" 16)
master_key=$(read_secret "${KIBANA_ENCRYPTION_KEY_FILE:-/run/secrets/kibana_encryption_key}" 32)

umask 077
mkdir -p "$conf"
install -m 0600 "$src_conf/kibana.yml" "$src_conf/node.options" "$conf/"
cat >>"$conf/kibana.yml" <<EOF

# --- Added by kibana-entrypoint from Docker secrets ---
elasticsearch.password: "$es_pw"
xpack.security.encryptionKey: "$(derive_key security "$master_key")"
xpack.encryptedSavedObjects.encryptionKey: "$(derive_key encrypted-saved-objects "$master_key")"
xpack.reporting.encryptionKey: "$(derive_key reporting "$master_key")"
EOF
unset es_pw master_key

export KBN_PATH_CONF="$conf"
exec /usr/local/bin/kibana-docker "$@"
