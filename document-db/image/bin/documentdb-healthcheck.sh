#!/bin/sh
# Healthcheck of every node: ping over TLS (the certificate covers "localhost"). ping needs no authentication.
exec mongosh --quiet --norc --tls --tlsCAFile /run/secrets/documentdb_tls_ca --host localhost:27017 \
  --eval 'quit(db.adminCommand("ping").ok === 1 ? 0 : 1)'
