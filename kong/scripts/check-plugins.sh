#!/usr/bin/env bash
# Checks custom plugins in plugins/: folder name, required files, and that KONG_PLUGINS
# is the same in env/kong.env and env/kong-migrations.env.
set -euo pipefail
cd "$(dirname "$0")/.."

enabled="$(sed -n 's/^KONG_PLUGINS=//p' env/kong.env)"
migrations="$(sed -n 's/^KONG_PLUGINS=//p' env/kong-migrations.env)"
rc=0

if [[ "$enabled" != "$migrations" ]]; then
  echo "KONG_PLUGINS differs: env/kong.env=$enabled, env/kong-migrations.env=$migrations"
  rc=1
fi

for dir in plugins/*/; do
  [[ -d "$dir" ]] || continue
  name="$(basename "$dir")"
  [[ "$name" =~ ^[a-z0-9-]+$ ]] || { echo "$name: folder name must match [a-z0-9-]+"; rc=1; }
  for file in handler.lua schema.lua; do
    [[ -f "$dir$file" ]] || { echo "$name: missing $file"; rc=1; }
  done
  [[ ",$enabled," == *",$name,"* ]] || echo "$name: not listed in KONG_PLUGINS, Kong will not load it"
done

exit "$rc"
