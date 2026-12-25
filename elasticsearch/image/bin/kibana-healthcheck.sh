#!/bin/bash
# Healthy = Kibana reports its overall status as "available". An unauthenticated /api/status call returns only the
# overall level, which is all this check needs: no credential is used.
set -euo pipefail

# Kibana serves under server.basePath only when server.rewriteBasePath is true; otherwise the proxy strips it.
prefix=""
[ "${SERVER_REWRITEBASEPATH:-false}" = "true" ] && prefix="${SERVER_BASEPATH:-}"
status=$(curl -sS --max-time 4 "http://127.0.0.1:5601${prefix}/api/status")
[[ "$status" =~ \"level\":\"available\" ]]
