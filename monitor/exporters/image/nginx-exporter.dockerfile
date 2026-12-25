# syntax=docker/dockerfile:1
# Rebuilt from source: upstream 1.5.4 ships Go 1.27.4 and x/net v0.62.0.
# Go 1.27.5 and x/net v0.64.0 fix CVE-2026-97044/97047/97048/97049/97050/97053 (HIGH).
# Drop this stage once an upstream release ships the fixed versions (check with trivy).
FROM public.ecr.aws/docker/library/golang:1.27.5-alpine3.24 AS build
ARG EXPORTER_VERSION=v1.5.4
RUN apk add --no-cache git=~2
WORKDIR /src
RUN git clone --depth 1 --branch "${EXPORTER_VERSION}" https://github.com/nginx/nginx-prometheus-exporter.git . \
 && go get golang.org/x/net@v0.64.0 \
 && go mod tidy \
 && CGO_ENABLED=0 go build -trimpath \
      -ldflags "-s -w -X github.com/prometheus/common/version.Version=${EXPORTER_VERSION#v}" \
      -o /out/nginx-prometheus-exporter

# Distroless-style image (no shell/wget): health comes from up{job="nginx"} and nginx_up in Prometheus.
FROM ghcr.io/nginx/nginx-prometheus-exporter:1.5.4
COPY --from=build /out/nginx-prometheus-exporter /usr/bin/nginx-prometheus-exporter
USER 1001:1001
