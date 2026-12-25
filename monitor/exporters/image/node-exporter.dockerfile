# syntax=docker/dockerfile:1
# Rebuilt from source: upstream v1.13.1 ships Go 1.27.4 and x/net v0.62.0.
# Go 1.27.5 and x/net v0.64.0 fix CVE-2026-97044/97047/97048/97049/97050/97053 (HIGH).
# Drop this stage once an upstream release ships the fixed versions (check with trivy).
FROM public.ecr.aws/docker/library/golang:1.27.5-alpine3.24 AS build
ARG EXPORTER_VERSION=v1.13.1
RUN apk add --no-cache git=~2
WORKDIR /src
RUN git clone --depth 1 --branch "${EXPORTER_VERSION}" https://github.com/prometheus/node_exporter.git . \
 && go get golang.org/x/net@v0.64.0 \
 && go mod tidy \
 && CGO_ENABLED=0 go build -trimpath -buildvcs=false -tags netgo \
      -ldflags "-s -w -X github.com/prometheus/common/version.Version=${EXPORTER_VERSION#v} \
                -X github.com/prometheus/common/version.Branch=HEAD" \
      -o /out/node_exporter .

FROM ghcr.io/prometheus/node-exporter:v1.13.1
COPY --from=build /out/node_exporter /bin/node_exporter
USER 65534:65534
