# seaweedfs

Single-node SeaweedFS (S3-compatible object storage) on the external network `devops-net`.

| Service | Image built from | Host port (loopback) | On `devops-net` |
|---|---|---|---|
| `seaweedfs` | source of `chrislusf/seaweedfs:4.59` on `alpine:3.25` | `8333` S3 | `http://seaweedfs:8333` |
| `seaweedfs-admin` | same image | `12535` web UI | shares the network of `seaweedfs` |

```
compose.yml               service, network, volume, secrets, limits, healthcheck
.env.example              every setting (no secrets)
config/filer.toml         filer metadata store
image/                    dockerfile, entrypoint (all server flags), healthcheck
scripts/init.sh           first-time setup: .env + secrets
scripts/scan.sh           trivy + grype on the built image, fails on any finding
scripts/shell.sh          weed shell (admin console)
```

## Setup

```bash
docker network create devops-net       # if it does not exist yet
scripts/init.sh                          # .env and secrets/ (never overwrites)
docker compose build
scripts/scan.sh                          # must report 0 findings
docker compose up -d --wait
```

## Web UI

<http://127.0.0.1:12535>, user `admin`, password in `secrets/admin_ui_password`. Buckets, files, users and keys.
On a remote server, open a tunnel first: `ssh -L 12535:127.0.0.1:12535 <server>`. The port is plain HTTP; containers on
`devops-net` can also reach the login page at `seaweedfs:12535`.

## Clients

S3 endpoint `http://seaweedfs:8333`, path-style addressing, any region (e.g. `us-east-1`).

The keys in `secrets/s3_admin_access_key` and `secrets/s3_admin_secret_key` are for operators: full admin. Give each
application its own key, limited to its buckets. Run `scripts/shell.sh` and type, with your own keys:

```
s3.bucket.create -name app1
s3.configure -user=app1 -access_key=... -secret_key=... -buckets=app1 -actions=Read,Write,List -apply
```

These users are stored in the `data` volume. To rotate the admin keys, replace the two files (at least 16 and 32
characters, mode 0444), then `docker compose up -d --force-recreate`.

## Differences from upstream

- `weed server` instead of the image's default `weed mini`, which also starts WebDAV and vector search, and an admin UI
  without a password. Here the UI is a separate container that requires one.
- Master, volume server and filer have no login, so they listen on the container's loopback only. The network sees
  8333 (S3), 18333 (S3 gRPC, whose admin calls need the key in `secrets/filer_jwt_key`) and 12535 (web UI, login).
- The container does not start without S3 keys; upstream would accept every request.
- Iceberg and Lance catalogs, message queue broker and telemetry to seaweedfs.com are off.
- uid 1000, read-only root filesystem, no capabilities.

## Images and CVEs

Scan 2026-12-24, trivy 0.74.0 and grype 0.124.0, all severities, linux/arm64 and linux/amd64: **0 findings**.

- Upstream 4.59 has one finding, reported by grype only: `GO-2026-7077` (`github.com/pkg/sftp` 1.13.12, crash of the
  SFTP server). Fixed here by building `weed` with 1.13.13.
- Upstream also ships three Rust binaries (`weed-volume`, `weed-worker`, `weed-vector`) whose dependencies the
  scanners did not read. They are not in this image.
- SeaweedFS publishes many advisories **without a CVE id**, which scanners do not report. The 58 published on
  2026-12-24 were filtered by version range: five have no upper bound. Four are fixed in the 4.59 source
  (GHSA-25hp-4mw7-9c75, GHSA-p983-2j86-34vj, GHSA-f27v-hgj3-g9xg, GHSA-whp2-qr7v-7cf3); GHSA-m3m8-mrgq-hf9h is about
  an admin UI without a password; the entrypoint here refuses to start one. The others were not re-tested. Check
  <https://github.com/seaweedfs/seaweedfs/security/advisories> along with each scan.

Version bump: `SEAWEEDFS_VERSION` in `.env` and `.env.example`; version, commit and sha256 in
`image/seaweedfs.dockerfile`. Then build and scan before deploying.

## Limits

- One node, no replica and **no backup script yet**: losing the `data` volume loses the objects.
- No TLS: keep the port on loopback or behind a TLS proxy.
- SSE-S3 (server-side encryption) keeps its master key unencrypted in the `data` volume, because no
  `WEED_S3_SSE_KEK_PASSPHRASE` is set. Set one before relying on it.
- `../monitor` does not scrape it yet.

## Rollback

Before an upgrade: `docker tag` the current image as `<tag>-previous` and back up the `data` volume. To go back,
restore the previous version, commit and sha256, `docker compose build`, `docker compose up -d --wait`. An older version
may not open data written by a newer one. `docker compose down` keeps the data; `down -v` deletes it.
