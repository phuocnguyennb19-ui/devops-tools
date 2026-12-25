# keycloak

Single-node Keycloak in production mode, behind OpenResty, on the shared PostgreSQL.

## First start

```bash
# ../postgres first: its init creates secrets/keycloak_db_password, provision.sh apply creates role + database
(cd ../postgres && scripts/provision.sh secrets && docker compose up -d --wait && scripts/provision.sh apply)

scripts/init.sh                                 # .env + secrets/keycloak_admin_password
docker compose --env-file .env config --quiet   # render
docker compose build
docker compose up -d --wait                     # healthy = /health/ready on port 9000
```

The first start creates the temporary admin `KC_BOOTSTRAP_ADMIN_USERNAME` with the password in
`secrets/keycloak_admin_password` (read it on the server, it is never printed). Log in at `${KC_HOSTNAME}/admin`,
create a permanent admin, then delete the temporary one. The bootstrap values are ignored once the master realm has
an admin.

## OTP authenticator (plugins/otp-authenticator)

Provider id `otp-authenticator`: logs a user in with `otp_assertion` (an RS256 JWT from the backend, with `sub`,
`exp`, `jti`, `otp_verified=true`), or falls back to username/password. Add it to an authentication flow and set
`backend_public_key` (PEM) in the step's config. nimbus-jose-jwt was raised from 9.37.3 to 9.48 (CVE-2025-53864);
the Keycloak dependencies follow `KEYCLOAK_VERSION` (build arg `-Dkeycloak.version`).

Known weaknesses of the plugin (code unchanged, review before production):
- The password fallback checks the password itself, so Keycloak's brute-force protection does not apply.
- Different answers for unknown user (404), disabled user (403) and wrong password (401) reveal which accounts
  exist.
- Used `jti`s are kept in memory without expiry: they grow forever and are forgotten on restart.
- `errorResponse` puts exception messages into JSON without escaping.

## Upgrade

1. Back up the database: `docker exec postgres pg_dump -U postgres -Fc keycloak > keycloak-$(date +%F).dump`.
2. Set `KEYCLOAK_VERSION`, `docker compose build` (the plugin is recompiled against it; a build error means the
   SPI changed), scan, `docker compose up -d --wait`. Keycloak migrates the schema at start, one way.

## Rollback

Retag the image you replace as `keycloak:<version>-previous` before building. Same version: set the old image back
and `docker compose up -d`. After a version change the schema has been migrated: restore the dump into the
`keycloak` database (`pg_restore --clean`), then start the previous image.

## Hardening

Non-root (uid 1000), read-only root filesystem (tmpfs for `/tmp` and `/opt/keycloak/data`), `cap_drop: ALL`,
`no-new-privileges`, memory limit without swap, pids and nofile limits, port on loopback, management port 9000
not published, passwords only in secret files. OpenResty sends `X-Forwarded-Proto: https` for this host
(Cloudflare terminates TLS); Keycloak trusts the X-Forwarded-* headers (`proxy-headers=xforwarded` in `config/keycloak.conf`), so the
port must stay unreachable except through OpenResty.

## Images and CVEs

Scan 2026-12-11 (`trivy image --severity HIGH,CRITICAL --ignore-unfixed`, `keycloak:26.8.2`): OS (UBI 9.9) 0,
plugin jar 0, **1 open**: CVE-2026-102554 in `guava-33.6.0-jre`, shipped by Keycloak itself (fixed in 33.7.2).
Not patched here: replacing a library inside Keycloak's Quarkus build is not supported; wait for the Keycloak
release that bumps it.

## Known limits

- One instance, local cache: no HA, sessions are lost on restart (users log in again).
- Metrics (`:9000/metrics`) are not scraped: monitor's Prometheus is not on `devops-net`.

## Configuration files

`config/keycloak.conf` is baked into the image: build options (database vendor, health, metrics, cache) and static
runtime options. A `KC_*` variable in `.env` wins over the runtime options. `docker compose build` applies a change.

## Own database

`scripts/init.sh --own-db` runs keycloak with its own PostgreSQL (`compose.db.yml`, container `keycloak-db`) instead of `../postgres`.
Moving existing data and rollback: `../README.md`, "One database per tool".
