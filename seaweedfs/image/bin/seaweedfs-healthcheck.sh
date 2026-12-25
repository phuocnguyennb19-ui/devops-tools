#!/bin/sh
# Healthy = master, volume server, filer and S3 gateway all answer. These endpoints need no login.
set -eu
for url in 9333/cluster/healthz 8080/healthz 8888/healthz 8333/healthz; do
  wget -q -T 2 -O /dev/null "http://127.0.0.1:$url"
done
