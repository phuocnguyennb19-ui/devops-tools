# syntax=docker/dockerfile:1
# PeerDB flow (Go): one image for flow-api, flow-worker, flow-snapshot-worker and the catalog
# migration job; compose picks the subcommand. Upstream publishes three images that differ only
# in ENTRYPOINT, so one image means one build, one scan and one tag to roll back.
# Built from the release source instead of reusing ghcr.io/peerdb-io/flow-*: the upstream binary
# carries Go stdlib and golang.org/x/net CVEs that are fixed by a newer toolchain and module.
# Pinned by version only. PEERDB_VERSION/PEERDB_COMMIT must match .env (compose passes both).
ARG PEERDB_VERSION=v0.37.18
ARG PEERDB_COMMIT=7259ca8e4fbf140bc078f4e403130b53b9aeb8db

FROM public.ecr.aws/docker/library/golang:1.27.5-alpine3.24 AS build
ARG PEERDB_VERSION
ARG PEERDB_COMMIT
SHELL ["/bin/ash", "-eo", "pipefail", "-c"]
# hadolint ignore=DL3018
RUN apk add --no-cache gcc geos-dev musl-dev
ENV GOTOOLCHAIN=local
# Upstream generates the gRPC/gateway Go code with buf before its image build (not committed):
# same plugin versions as PeerDB's buf.gen.yaml, built locally (build stage only).
RUN --mount=type=cache,target=/go/pkg/mod \
    go install github.com/bufbuild/buf/cmd/buf@v1.76.0 \
 && go install google.golang.org/protobuf/cmd/protoc-gen-go@v1.36.11 \
 && go install google.golang.org/grpc/cmd/protoc-gen-go-grpc@v1.6.1 \
 && go install github.com/grpc-ecosystem/grpc-gateway/v2/protoc-gen-grpc-gateway@v2.28.0
# --checksum pins the tag to the expected commit: a moved tag fails the build.
ADD --checksum=${PEERDB_COMMIT} https://github.com/PeerDB-io/peerdb.git#${PEERDB_VERSION} /src
COPY image/buf.gen.flow.yaml /src/buf.gen.flow.yaml
WORKDIR /src
RUN buf generate --template buf.gen.flow.yaml protos
WORKDIR /src/flow
ENV CGO_ENABLED=1 \
    GOFLAGS=-mod=mod
# Module bumps for CVEs fixed upstream after the release (see docs/vulnerability-scan.md).
# Drop a line once PEERDB_VERSION ships that version or newer.
RUN --mount=type=cache,target=/go/pkg/mod \
    rm -f go.work go.work.sum \
 && go get golang.org/x/net@v0.64.0 \
 && go generate \
 && go build -trimpath -ldflags "-s -w" -o /out/peer-flow . \
 && go version -m /out/peer-flow | grep -E '^\s+(go|dep\s+golang.org/x/net)\s'

FROM public.ecr.aws/docker/library/alpine:3.24.4
ARG PEERDB_VERSION
ARG PEERDB_COMMIT

LABEL org.opencontainers.image.title="peerdb-flow" \
      org.opencontainers.image.version="${PEERDB_VERSION}" \
      org.opencontainers.image.revision="${PEERDB_COMMIT}" \
      org.opencontainers.image.source="https://github.com/PeerDB-io/peerdb" \
      org.opencontainers.image.licenses="AGPL-3.0"

# Same trust anchors as upstream: system CAs plus the AWS RDS global bundle (peers on RDS).
ADD --checksum=sha256:90a6f1a7978a1b1b096dca6c57511ca48d3b8cf052f8e704baf358f34ea2f21b \
    https://truststore.pki.rds.amazonaws.com/global/global-bundle.pem \
    /usr/local/share/ca-certificates/global-aws-rds-bundle.pem

# geos: CGO dependency of the binary (PostGIS types). postgresql-client: upstream ships it in
# flow-worker for pg_dump-based schema features. Package versions are not pinned: Alpine drops
# old versions from its mirrors, which would break rebuilds.
# hadolint ignore=DL3018
RUN apk upgrade --no-cache \
 && apk add --no-cache ca-certificates geos postgresql-client \
 && update-ca-certificates \
 && addgroup -S -g 1000 peerdb \
 && adduser -S -D -H -u 1000 -G peerdb -h /home/peerdb -s /sbin/nologin peerdb

COPY --from=build /out/peer-flow /usr/local/bin/peer-flow
COPY --chmod=0555 image/file-env.sh /usr/local/bin/file-env

ENV TZ=UTC \
    PEERDB_VERSION_SHA_SHORT=${PEERDB_VERSION} \
    OTEL_METRIC_EXPORT_INTERVAL=10000 \
    OTEL_EXPORTER_OTLP_COMPRESSION=gzip

WORKDIR /tmp
USER 1000:1000
EXPOSE 8112 8113
ENTRYPOINT ["/usr/local/bin/file-env", "/usr/local/bin/peer-flow"]
CMD ["api", "--port", "8112", "--gateway-port", "8113"]
