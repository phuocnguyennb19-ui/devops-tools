# syntax=docker/dockerfile:1
# SeaweedFS, rebuilt from the release source of chrislusf/seaweedfs:<version> + CVE fixes, see README
# "Images and CVEs":
# - github.com/pkg/sftp 1.13.12 -> 1.13.13 (GO-2026-7077, GHSA-2cq8-f6vp-3rjq). Drop the `go get` once a release
#   ships it (check with scripts/scan.sh).
# - Only the Go binary `weed` is included. The upstream image also ships weed-volume, weed-worker and weed-vector
#   (Rust, ~540 MB): this stack does not run them, and scanners cannot read their dependencies.
# Version bump: SEAWEEDFS_VERSION here and in .env, plus the commit and sha256 of that tag.
ARG ALPINE_VERSION=3.25

FROM --platform=$BUILDPLATFORM public.ecr.aws/docker/library/golang:1.27.5-alpine AS build
ARG SEAWEEDFS_VERSION=4.59
ARG SEAWEEDFS_COMMIT=60e76eee9
ARG SEAWEEDFS_SHA256=4d822154500c2cea95d2a8289e18bba8470e0cb1f8b5b8f698976e0e3a18dfea
ARG SFTP_VERSION=1.13.13
ADD --checksum=sha256:${SEAWEEDFS_SHA256} \
    https://github.com/seaweedfs/seaweedfs/archive/refs/tags/${SEAWEEDFS_VERSION}.tar.gz /tmp/seaweedfs.tgz
WORKDIR /src
RUN tar -xzf /tmp/seaweedfs.tgz --strip-components=1
ARG TARGETOS TARGETARCH
RUN --mount=type=cache,target=/go/pkg/mod --mount=type=cache,target=/root/.cache/go-build \
    go get "github.com/pkg/sftp@v${SFTP_VERSION}" \
 && CGO_ENABLED=0 GOOS=$TARGETOS GOARCH=$TARGETARCH go build -trimpath -o /out/weed \
      -ldflags "-s -w -X github.com/seaweedfs/seaweedfs/weed/util/version.COMMIT=${SEAWEEDFS_COMMIT}" ./weed

FROM public.ecr.aws/docker/library/alpine:${ALPINE_VERSION}
# hadolint ignore=DL3018
RUN apk upgrade --no-cache \
 && apk add --no-cache ca-certificates-bundle \
 && addgroup -g 1000 seaweed \
 && adduser -D -H -u 1000 -G seaweed seaweed \
 && install -d -o 1000 -g 1000 -m 0750 /data
COPY --from=build --chmod=0555 /out/weed /usr/bin/weed
COPY --chmod=0555 image/bin/seaweedfs-entrypoint.sh /usr/local/bin/seaweedfs-entrypoint
COPY --chmod=0555 image/bin/seaweedfs-healthcheck.sh /usr/local/bin/seaweedfs-healthcheck

# FIPS 140-3 mode as in the upstream image; weed refuses to start when the two values differ.
ENV HOME=/tmp GODEBUG=fips140=on WEED_FIPS_MODE=on
USER 1000:1000
WORKDIR /data
VOLUME /data
EXPOSE 8333
HEALTHCHECK --interval=10s --timeout=5s --start-period=60s --retries=6 \
  CMD ["seaweedfs-healthcheck"]
ENTRYPOINT ["seaweedfs-entrypoint"]
CMD ["server"]
