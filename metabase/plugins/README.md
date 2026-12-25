# plugins

Extra Metabase drivers baked into the image. Empty by default: the official drivers (PostgreSQL,
MySQL/MariaDB, SQL Server, Oracle, BigQuery, Snowflake, Redshift, ClickHouse, MongoDB, Druid, …)
ship inside `metabase.jar` and need nothing here.

Only `*.jar` files in this folder enter the build context (`.dockerignore`). At start the
entrypoint copies them into `MB_PLUGINS_DIR` (`/plugins`, a tmpfs), next to the drivers Metabase
extracts there itself.

Adding a community driver:

1. Take the release built for the running Metabase version (the driver's release notes give the
   supported Metabase range). A driver built for another major version usually fails to load.
2. Verify the checksum the project publishes: `shasum -a 256 <driver>.jar`.
3. Copy the jar here, record it in the table below, then `scripts/deploy.sh build && scripts/deploy.sh up`
   (the replaced image is kept as `<tag>-previous`).
4. Check the log: `docker compose logs metabase | grep -i 'plugin'`.
5. Driver jars are third-party code with full access to the JVM: Trivy scans them with the image.

| Driver jar | Version | Metabase range | SHA-256 | Source |
|---|---|---|---|---|
| (none) | | | | |
