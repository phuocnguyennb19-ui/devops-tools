#!/bin/bash
# The login page answers once Dashboards is connected to OpenSearch.
set -euo pipefail
curl -sSf -o /dev/null --max-time 4 http://127.0.0.1:5601/app/login
