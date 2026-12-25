#!/bin/bash
# Healthy = the server answers on HTTP. /ping needs no login.
set -euo pipefail
[ "$(wget -qO- -T 4 -t 1 http://127.0.0.1:8123/ping)" = "Ok." ]
