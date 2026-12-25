# postgres-app

Single-node PostgreSQL 18 for the backend services, on the external network `devops-net`. Same image recipe
and hardening as `../postgres`, which stays the server of the tooling (Kong, PeerDB, Temporal, Keycloak, Metabase).
Two servers, so that connections, load, restarts and CDC slots of one side do not affect the other.

| | |
|---|---|
| From `devops-net` | `postgres-app:5432` |
| From the host | `127.0.0.1:5433` (`POSTGRES_BIND_IP`, `POSTGRES_PORT`) |
| Volume | `postgres-app_postgres-app-data` |
| Superuser | `postgres`, password in `secrets/postgres_superuser_password` |

## Setup

```bash
docker network create devops-net     # if it does not exist yet
scripts/init.sh                        # .env and every password in secrets/ (never overwrites)
docker compose build
docker compose up -d --wait
scripts/provision.sh apply             # roles + databases; rerun after rotating a secret file
```

## Services

Role name = database name; the password is `secrets/<name>_db_password`. Each role owns its database and cannot connect
to the others.

| Service | Role and database |
|---|---|
| `orders-api` | `orders` |
| `users-api` | `users` |

- Example names: replace them with your own services.
- To move a service, copy its data first, then point `DB_DSN` (and `DB_DSN_SLAVES` / `DB_DSN_SHADOW` where set) to
  `postgres-app:5432`. There is no replica: a separate read DSN has to use the same server.
- New service: add its name to `APPS` in `scripts/provision.sh` and its secret in both places in `compose.yml`, then
  `scripts/provision.sh secrets`, `docker compose up -d --wait`, `scripts/provision.sh apply`.

**Connections:** `POSTGRES_MAX_CONNECTIONS` (400) must cover the sum of every service's `DB_MAX_CONN` times its replicas.

## CDC with PeerDB

`wal_level=logical` is on. `provision.sh` creates no replication role; per source database, as the superuser:

```sql
CREATE ROLE peerdb_cdc LOGIN REPLICATION PASSWORD '...';   -- once per server
GRANT CONNECT ON DATABASE orders TO peerdb_cdc;
\c orders
GRANT USAGE ON SCHEMA public TO peerdb_cdc;
GRANT SELECT ON ALL TABLES IN SCHEMA public TO peerdb_cdc;
ALTER DEFAULT PRIVILEGES FOR ROLE orders IN SCHEMA public GRANT SELECT ON TABLES TO peerdb_cdc;
CREATE PUBLICATION peerdb_wallet FOR TABLES IN SCHEMA public;
```

A stopped mirror holds WAL back up to `POSTGRES_MAX_SLOT_WAL_KEEP_SIZE` (10 GB). Past that its slot is invalidated and
the mirror needs a resync; the services keep running. Keep more free disk than that. Check with:

```sql
SELECT slot_name, active, wal_status, pg_size_pretty(safe_wal_size) FROM pg_replication_slots;
```

## Backup and restore

```bash
scripts/backup.sh --keep 14                                        # backups/postgres-app-<UTC time>/, no schedule by itself
scripts/restore.sh backups/postgres-app-<time> orders              # drill: into a new database orders_restore
scripts/restore.sh backups/postgres-app-<time> orders --replace    # DESTRUCTIVE: stop the service first
```

The dumps hold customer data and password hashes: copy them, encrypted, to another host.

## Rollback

Set the previous `POSTGRES_STACK_TAG`, then `docker compose up -d`. `docker compose down` keeps the data, `down -v`
deletes it. A different major version cannot open the data directory.

## Limits

- One node, no replica. No WAL archiving, so no point-in-time recovery: a restore loses what was written since the last
  dump. Decide on this before important data lives here.
- No TLS: keep the port on loopback.
- `../monitor` does not scrape this server yet.

## Configuration files

`config/postgresql.conf` (mounted read-only): static server settings. Sizing stays in `.env` (`POSTGRES_*`), passed as
flags that win over the file. `docker compose restart` applies a change.
