#!/usr/bin/env bash
# Prepares the backend for Fluent Bit: ingest pipeline (parses JSON log lines), index templates and retention.
# Idempotent; run it before the first `up` and after changing the retention.
#
# Usage: scripts/setup-index.sh opensearch|elasticsearch [retention days, default 14]
# Calls the API from inside the running container; the admin password never leaves it.
set -euo pipefail

backend=${1:-}
days=${2:-14}
[[ "$days" =~ ^[1-9][0-9]*$ ]] || { echo "retention must be a number of days" >&2; exit 2; }
case "$backend" in
  opensearch)
    json_type=flat_object lifecycle=''
    # shellcheck disable=SC2016 # expanded inside the container
    call='printf "user = \"admin:%s\"\n" "$(cat /run/secrets/os_admin_password)" >/tmp/.api; trap "rm -f /tmp/.api" EXIT
      curl -sS -K /tmp/.api --cacert /run/secrets/os_ca_crt -w "\n%{http_code}" -H "Content-Type: application/json" -X "$1" "https://localhost:9200/$2" --data-binary @-' ;;
  elasticsearch)
    json_type=flattened lifecycle='"index.lifecycle.name": "docker-retention",'
    # shellcheck disable=SC2016
    call='printf "user = \"admin:%s\"\n" "$(cat /run/secrets/es_admin_password)" >/tmp/.api; trap "rm -f /tmp/.api" EXIT
      curl -sS -K /tmp/.api -w "\n%{http_code}" -H "Content-Type: application/json" -X "$1" "http://localhost:9200/$2" --data-binary @-' ;;
  *) echo "usage: $0 opensearch|elasticsearch [retention days]" >&2; exit 2 ;;
esac

api() { # api <method> <path>, body on stdin; prints the response body, fails on an HTTP error
  local out code
  out=$(docker exec -i "$backend" bash -c "umask 077; $call" api "$1" "$2")
  code=${out##*$'\n'}
  out=${out%$'\n'*}
  if [ "$code" -ge 300 ]; then echo "$1 $2: HTTP $code $out" >&2; return 1; fi
  printf '%s' "$out"
}

# JSON lines are also stored under "json" as one flat field: apps that disagree on a field's type cannot make the
# index reject records, and the number of mapped fields stays constant.
api PUT _ingest/pipeline/docker-logs >/dev/null <<'JSON'
{"description": "Parse JSON log lines into the json field",
 "processors": [{"json": {"field": "message", "target_field": "json", "ignore_failure": true,
   "if": "ctx.message != null && ctx.message.startsWith('{')"}}]}
JSON
echo "ingest pipeline docker-logs: ok"

api PUT _index_template/docker-logs >/dev/null <<JSON
{"index_patterns": ["docker-logs-*"], "priority": 200, "template": {
  "settings": {$lifecycle "index.default_pipeline": "docker-logs", "index.number_of_shards": 1, "index.number_of_replicas": 0},
  "mappings": {"properties": {
    "@timestamp": {"type": "date_nanos"}, "message": {"type": "text"}, "json": {"type": "$json_type"},
    "stream": {"type": "keyword"}, "host": {"type": "keyword"},
    "container_id": {"type": "keyword"}, "container_name": {"type": "keyword"},
    "compose_project": {"type": "keyword"}, "compose_service": {"type": "keyword"}}}}}
JSON
echo "index template docker-logs-*: ok"

api PUT _index_template/docker-metrics >/dev/null <<JSON
{"index_patterns": ["docker-metrics-*"], "priority": 200, "template": {
  "settings": {$lifecycle "index.number_of_shards": 1, "index.number_of_replicas": 0},
  "mappings": {
    "dynamic_templates": [{"strings": {"match_mapping_type": "string", "mapping": {"type": "keyword"}}}],
    "properties": {"@timestamp": {"type": "date_nanos"}, "host": {"type": "keyword"}, "metric": {"type": "keyword"}}}}}
JSON
echo "index template docker-metrics-*: ok"

if [ "$backend" = elasticsearch ]; then
  api PUT _ilm/policy/docker-retention >/dev/null <<JSON
{"policy": {"phases": {"delete": {"min_age": "${days}d", "actions": {"delete": {}}}}}}
JSON
else
  # Updating an existing ISM policy needs its current sequence number.
  query=''
  if current=$(api GET _plugins/_ism/policies/docker-retention </dev/null 2>/dev/null); then
    seq=$(sed -E 's/.*"_seq_no":([0-9]+).*/\1/' <<< "$current")
    term=$(sed -E 's/.*"_primary_term":([0-9]+).*/\1/' <<< "$current")
    query="?if_seq_no=$seq&if_primary_term=$term"
  fi
  api PUT "_plugins/_ism/policies/docker-retention$query" >/dev/null <<JSON
{"policy": {"description": "Delete docker-* and audit indices after ${days} days", "default_state": "hot",
  "states": [
    {"name": "hot", "actions": [], "transitions": [{"state_name": "delete", "conditions": {"min_index_age": "${days}d"}}]},
    {"name": "delete", "actions": [{"delete": {}}], "transitions": []}],
  "ism_template": [{"index_patterns": ["docker-logs-*", "docker-metrics-*", "security-auditlog-*"], "priority": 100}]}}
JSON
fi
echo "retention: ${days} days"
