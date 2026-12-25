# syntax=docker/dockerfile:1
# Rebuilt from source: upstream v1.12.0 ships Go 1.27.4 and x/net v0.62.0, and klauspost/compress v1.20.0 (CVE-2026-116591).
# Go 1.27.5 and x/net v0.64.0 fix CVE-2026-97044/97047/97048/97049/97050/97053 (HIGH).
# Drop this stage once an upstream release ships the fixed versions (check with trivy).
FROM public.ecr.aws/docker/library/golang:1.27.5-alpine3.24 AS build
ARG EXPORTER_VERSION=v1.12.0
RUN apk add --no-cache git=~2
WORKDIR /src
RUN git clone --depth 1 --branch "${EXPORTER_VERSION}" https://github.com/danielqsj/kafka_exporter.git . \
 && go get golang.org/x/net@v0.64.0 github.com/klauspost/compress@v1.20.2 \
 && go mod tidy \
 && CGO_ENABLED=0 go build -trimpath -buildvcs=false -tags netgo \
      -ldflags "-s -w -X github.com/prometheus/common/version.Version=${EXPORTER_VERSION#v} \
                -X github.com/prometheus/common/version.Branch=HEAD" \
      -o /out/kafka_exporter .

FROM danielqsj/kafka-exporter:v1.12.0
COPY --from=build /out/kafka_exporter /bin/kafka_exporter
USER 65534:65534
HEALTHCHECK --interval=30s --timeout=5s --start-period=30s --retries=3 \
  CMD ["wget", "-q", "-O", "/dev/null", "http://127.0.0.1:9308/healthz"]
