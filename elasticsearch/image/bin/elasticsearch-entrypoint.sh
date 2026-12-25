#!/bin/bash
# Builds the runtime config directory on a tmpfs, creates the file-realm users from Docker secrets, then starts
# Elasticsearch through the upstream docker-entrypoint.sh. Least privilege per client:
#   admin          operators, healthcheck, scripts/backup.sh and restore.sh: role superuser
#   app            applications: role app_rw = ES_APP_INDEX_PRIVILEGES on ES_APP_INDEX_PATTERNS, cluster monitor
#   kibana-server  Kibana's connection to Elasticsearch: role kibana_system
# Users are rewritten on every start, so a restart restores the intended set and rotating a password is
# "replace the secret file, recreate the container". Only bcrypt hashes are stored (config/users on the tmpfs);
# passwords reach elasticsearch-users on stdin, never on a command line or in the environment.
set -euo pipefail

src_conf=/usr/share/elasticsearch/config
conf=/run/elasticsearch/config

fail() {
  echo "elasticsearch-entrypoint: $*" >&2
  exit 1
}

read_password() {
  [ -s "$1" ] || fail "secret $1 is missing or empty"
  [ -r "$1" ] || fail "secret $1 is not readable by uid $(id -u)"
  local pw
  pw=$(<"$1")
  [[ "$pw" =~ ^[A-Za-z0-9_.+/=-]+$ ]] || fail "secret $1 must contain only [A-Za-z0-9_.+/=-] (openssl rand -base64 32)"
  [ "${#pw}" -ge 16 ] || fail "secret $1 must be at least 16 characters"
  printf '%s' "$pw"
}

# "a,b,c" -> '"a", "b", "c"' after checking every item against a pattern; nothing else reaches roles.yml.
yaml_list() {
  local name=$1 pattern=$2 value=$3 out="" item
  [ -n "$value" ] || fail "$name is empty"
  IFS=',' read -ra items <<<"$value"
  for item in "${items[@]}"; do
    item="${item// /}"
    [[ "$item" =~ $pattern ]] || fail "$name: '$item' is not allowed"
    out+="${out:+, }\"$item\""
  done
  printf '%s' "$out"
}

add_user() {
  local user=$1 role=$2 pw=$3 out
  # The tool prints its password prompts; show its output only when it fails.
  out=$(printf '%s\n%s\n' "$pw" "$pw" | elasticsearch-users useradd "$user" -r "$role" 2>&1) \
    || fail "cannot create user $user: $out"
}

admin_pw=$(read_password "${ES_ADMIN_PASSWORD_FILE:-/run/secrets/es_admin_password}")
app_pw=$(read_password "${ES_APP_PASSWORD_FILE:-/run/secrets/es_app_password}")
kibana_pw=$(read_password "${ES_KIBANA_PASSWORD_FILE:-/run/secrets/es_kibana_password}")
[ "$admin_pw" != "$app_pw" ] && [ "$admin_pw" != "$kibana_pw" ] && [ "$app_pw" != "$kibana_pw" ] \
  || fail "es_admin_password, es_app_password and es_kibana_password must all differ"

export ES_CLUSTER_NAME="${ES_CLUSTER_NAME:-elasticsearch}"
[[ "$ES_CLUSTER_NAME" =~ ^[a-z0-9][a-z0-9_-]*$ ]] || fail "ES_CLUSTER_NAME must match [a-z0-9][a-z0-9_-]*"
export ES_ML_ENABLED="${ES_ML_ENABLED:-false}"
[[ "$ES_ML_ENABLED" =~ ^(true|false)$ ]] || fail "ES_ML_ENABLED must be true or false"
heap="${ES_HEAP_SIZE:?ES_HEAP_SIZE is required}"
[[ "$heap" =~ ^[1-9][0-9]*[mg]$ ]] || fail "ES_HEAP_SIZE must look like 512m or 2g"

# Index names cannot start with "." here: the app user never gets system or hidden indices.
app_indices=$(yaml_list ES_APP_INDEX_PATTERNS '^[a-z0-9*][a-z0-9_*+-]*$' "${ES_APP_INDEX_PATTERNS:-app-*}")
app_privileges=$(yaml_list ES_APP_INDEX_PRIVILEGES \
  '^(read|write|index|create|create_doc|delete|create_index|delete_index|view_index_metadata|monitor|manage|maintenance|auto_configure)$' \
  "${ES_APP_INDEX_PRIVILEGES:-read,write,create_index,view_index_metadata}")

umask 077
mkdir -p "$conf"
cp -R "$src_conf/." "$conf/"
cat >"$conf/roles.yml" <<EOF
app_rw:
  cluster: ["monitor"]
  indices:
    - names: [$app_indices]
      privileges: [$app_privileges]
EOF
: >"$conf/users"
: >"$conf/users_roles"

export ES_PATH_CONF="$conf"
add_user admin superuser "$admin_pw"
add_user app app_rw "$app_pw"
add_user kibana-server kibana_system "$kibana_pw"
unset admin_pw app_pw kibana_pw

export ES_JAVA_OPTS="-Xms$heap -Xmx$heap"
exec /usr/local/bin/docker-entrypoint.sh eswrapper "$@"
