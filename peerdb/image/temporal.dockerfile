# syntax=docker/dockerfile:1
# Temporal (workflow engine PeerDB runs its mirrors on): one image for the server, the schema job
# and the namespace job. Built from the release sources of temporal-server/temporal-sql-tool and
# the temporal CLI instead of temporalio/server + temporalio/admin-tools: the published binaries
# are built with Go 1.26.11 and golang.org/x/net v0.62.0, both with fixed CVEs.
# temporalio/auto-setup (used by the PeerDB quickstart) is not used: Temporal documents it as a
# development image and stopped publishing it after 1.29.
# Pinned by version only. TEMPORAL_VERSION must match .env (compose passes it).
ARG TEMPORAL_VERSION=v1.32.3
ARG TEMPORAL_COMMIT=c8674d7ed1aca1ffa9836bfb66e39e9d35c7745f
ARG TEMPORAL_CLI_VERSION=v1.10.4
ARG TEMPORAL_CLI_COMMIT=5e404d3d7feb4fa59cd29fbe147e9b6e399d14e3

FROM public.ecr.aws/docker/library/golang:1.27.5-alpine3.24 AS build
ARG TEMPORAL_VERSION
ARG TEMPORAL_COMMIT
ARG TEMPORAL_CLI_VERSION
ARG TEMPORAL_CLI_COMMIT
SHELL ["/bin/ash", "-eo", "pipefail", "-c"]
ENV CGO_ENABLED=0 \
    GOTOOLCHAIN=local \
    GOFLAGS=-mod=mod
# --checksum pins each tag to the expected commit: a moved tag fails the build.
ADD --checksum=${TEMPORAL_COMMIT} https://github.com/temporalio/temporal.git#${TEMPORAL_VERSION} /src/temporal
ADD --checksum=${TEMPORAL_CLI_COMMIT} https://github.com/temporalio/cli.git#${TEMPORAL_CLI_VERSION} /src/cli
# Module bumps for CVEs fixed after the release (see docs/vulnerability-scan.md); drop them once
# the pinned versions ship golang.org/x/net >= v0.64.0.
WORKDIR /src/temporal
RUN --mount=type=cache,target=/go/pkg/mod \
    go get golang.org/x/net@v0.64.0 \
 && go build -tags disable_grpc_modules -trimpath -ldflags "-s -w" -o /out/temporal-server ./cmd/server \
 && go build -tags disable_grpc_modules -trimpath -ldflags "-s -w" -o /out/temporal-sql-tool ./cmd/tools/sql
WORKDIR /src/cli
RUN --mount=type=cache,target=/go/pkg/mod \
    go get golang.org/x/net@v0.64.0 \
 && go build -trimpath \
      -ldflags "-s -w -X github.com/temporalio/cli/internal/temporalcli.Version=${TEMPORAL_CLI_VERSION#v}" \
      -o /out/temporal ./cmd/temporal \
 && for b in /out/*; do go version -m "$b" | grep -E '^\s+(go|dep\s+golang.org/x/net)\s'; done

FROM public.ecr.aws/docker/library/alpine:3.24.4
ARG TEMPORAL_VERSION
ARG TEMPORAL_CLI_VERSION

LABEL org.opencontainers.image.title="peerdb-temporal" \
      org.opencontainers.image.version="${TEMPORAL_VERSION}" \
      org.opencontainers.image.description="temporal-server, temporal-sql-tool, temporal CLI ${TEMPORAL_CLI_VERSION}" \
      org.opencontainers.image.source="https://github.com/temporalio/temporal" \
      org.opencontainers.image.licenses="MIT"

# Same base packages and uid as the upstream server image.
# hadolint ignore=DL3018
RUN apk upgrade --no-cache \
 && apk add --no-cache ca-certificates tzdata \
 && addgroup -S -g 1000 temporal \
 && adduser -S -D -H -u 1000 -G temporal -h /etc/temporal -s /sbin/nologin temporal

COPY --from=build /out/ /usr/local/bin/
COPY --from=build /src/temporal/schema/postgresql /etc/temporal/schema/postgresql
COPY --chmod=0555 image/file-env.sh /usr/local/bin/file-env
COPY --chmod=0555 image/temporal-run.sh /usr/local/bin/temporal-run

WORKDIR /etc/temporal
USER 1000:1000
EXPOSE 7233
ENTRYPOINT ["/usr/local/bin/file-env", "/usr/local/bin/temporal-run"]
CMD ["server"]
