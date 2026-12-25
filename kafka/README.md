# kafka-stack

Single-node Kafka (KRaft, broker and controller in one process) and Kafka UI, run with Docker Compose on the
external network `devops-net`.

| Service | Image built from | Upstream (pinned by version, no digest) |
|---|---|---|
| `kafka-1` | `image/kafka.dockerfile` | `confluentinc/cp-kafka:8.4.1` (Apache Kafka 4.x, UBI9) |
| `kafka-ui` | `image/kafka-ui.dockerfile` | `kafbat/kafka-ui:ce0a7b2` (main-branch build 2026-11-28, Spring Boot 4.1.2; the maintained fork of `provectuslabs/kafka-ui`) |

Images are tagged `${IMAGE_REGISTRY}/<svc>:${KAFKA_STACK_TAG}`; `IMAGE_REGISTRY=registry.example.com/devops` is
required in `.env` (publish with `docker compose push`). Upstream versions live in the
Dockerfiles (`ARG KAFKA_VERSION`, `ARG KAFKA_UI_VERSION`), not in `.env`.

## First-time setup

1. `.env`: copy from `.env.example` and fill it in. Both containers receive the whole file (`env_file`). cp-kafka
   turns every `KAFKA_*` into a broker property, so `image/kafka-entrypoint.sh` drops the helper variables first: add
   any new helper `KAFKA_*` name to its list. On an existing `.env`, `scripts/init.sh` adds the missing keys.
   - `KAFKA_CLUSTER_ID`: generate once (`docker run --rm confluentinc/cp-kafka:8.4.1 kafka-storage random-uuid`);
     never change it once the volume holds data.
   - Network: `docker network create devops-net` if it does not exist yet.
2. Kafka UI password (login form, user `KAFKA_UI_ADMIN_USER`, default `admin`):

   ```bash
   mkdir -p secrets && chmod 700 secrets
   openssl rand -base64 24 | tr -d '\n' > secrets/kafka_ui_admin_password
   chmod 0444 secrets/kafka_ui_admin_password   # the container runs as uid 100 and must be able to read it
   ```

   The password is read through Spring `configtree` from the secret file, not from an environment variable, so it
   does not show up in `docker inspect`.

## Build, check, deploy

```bash
docker compose --env-file .env.example config --quiet        # render
hadolint image/*.dockerfile
docker compose build                                          # uses KAFKA_STACK_TAG from .env
for s in kafka kafka-ui; do
  trivy image -q --scanners vuln --severity HIGH,CRITICAL --ignore-unfixed registry.example.com/devops/$s:$KAFKA_STACK_TAG
done
docker compose up -d
docker compose ps                                             # both must be "healthy"
```

Use a new tag for every build (`YYYY.MM.DD-N`): `apk upgrade` pulls the latest patches, so two builds with the same
tag can differ.

## Rollback

Set `KAFKA_STACK_TAG` back to the previous tag (the old image is still local), then `docker compose up -d`. Data lives
in the volume `kafka-stack_kafka-1-data` and is not touched. Do not roll Kafka back below the version that has
already written metadata to the volume (KRaft `metadata.version` only goes up).

## Images and CVEs

- **kafka**: cp-kafka 8.x is UBI9 micro, with no `dnf`/`microdnf`/`rpm`. The `rpmfix` stage runs
  `dnf --installroot` against a copy of the image's rpmdb to upgrade `sqlite-libs`, then copies the library and
  rpmdb back (version pinned: the build fails when the UBI repo has a newer release; then update the pin or drop the
  stage). `guava` 32.0.1 in `cp-base-java-micro` is replaced with 33.7.2-jre (+ `failureaccess` 1.0.3).
- **kafka-ui**: the base is kafbat's main build `ce0a7b2`, pinned by its commit tag. The latest release v1.5.1 uses
  `spring-webflux` 6.2.19 (CVE-2026-47890, CVE-2026-47892, CRITICAL), fixed only in Spring 7; `ce0a7b2` is the first
  build on Spring Boot 4.1.2 / webflux 7.0.10 (kafbat PR #2081) and already ships patched guava, snappy, nimbus and
  log4j. The Dockerfile only runs `apk upgrade` and replaces `org.json` 20250107 → 20260719 (CVE-2026-59171,
  MEDIUM) inside `/api.jar` (nested jars stay STORED; `classpath.idx`/`layers.idx` are updated). Once kafbat
  releases v1.6+, move `KAFKA_UI_VERSION` to that release tag.
- Jars downloaded from Maven Central are verified with `--checksum=sha256`.

Scan results 2026-12-08 (`trivy image --severity HIGH,CRITICAL --ignore-unfixed`, tag `2026.12.08-2`):

| Image | Before (old image) | After | Remaining / reason |
|---|---|---|---|
| kafka | `cp-kafka:7.5.0`: 196 OS + 43 jar + 14 python | 0 | – |
| kafka-ui | `provectuslabs/kafka-ui:v0.7.2`: 60 jar | 0 (0 at every severity) | – |

Trade-off: `ce0a7b2` is an unreleased build (Spring Boot 3 → 4). Tested 2026-12-08: healthcheck, login form,
unauthenticated access blocked, browsing clusters/topics/messages. Rollback: tag `2026.12.08-1` (v1.5.1, still has the
2 CRITICAL CVEs above).

## Known limits (not HA)

- 1 broker, replication factor 1: losing the node means losing the service; a disk failure means losing data. HA
  needs ≥ 3 nodes (controller quorum of 3, `min.insync.replicas=2`, RF 3).
- The EXTERNAL listener is PLAINTEXT with no authentication, so it is published on loopback only. For clients outside
  the host set `KAFKA_BIND_IP` to a trusted interface plus a firewall rule, or add SASL_SSL.
- No backup of the Kafka volume yet.

## Configuration files

| File | Purpose |
|---|---|
| `config/server.properties` | broker: KRaft, topic defaults, retention. A `KAFKA_*` variable in `.env` wins over it |
| `config/kafka-ui.yml` | Kafka UI: clusters, login type |

Both are mounted read-only: `docker compose restart <service>` applies a change.
