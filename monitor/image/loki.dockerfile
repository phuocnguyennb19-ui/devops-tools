# syntax=docker/dockerfile:1
# Rebuilt from source: upstream 3.7.11 ships Go 1.26.10 and x/net v0.62.0.
# Go 1.27.5 and x/net v0.64.0 fix CVE-2026-97044/97047/97048/97049/97050/97053 (HIGH).
# Drop this stage once an upstream release ships the fixed versions (check with trivy).
FROM public.ecr.aws/docker/library/golang:1.27.5-alpine3.24 AS build
ARG LOKI_VERSION=v3.7.11
RUN apk add --no-cache git=~2
WORKDIR /src
RUN git clone --depth 1 --branch "${LOKI_VERSION}" https://github.com/grafana/loki.git .
RUN go get golang.org/x/net@v0.64.0 && go mod vendor
RUN CGO_ENABLED=0 go build -mod vendor -trimpath -buildvcs=false -tags netgo \
      -ldflags "-s -w -X github.com/grafana/loki/v3/pkg/util/build.Version=${LOKI_VERSION#v} \
                -X github.com/grafana/loki/v3/pkg/util/build.Branch=HEAD" \
      -o /out/loki ./cmd/loki

# The image has no shell or wget, so health is watched by Prometheus (up{job="loki"}) instead of HEALTHCHECK.
FROM grafana/loki:3.7.11
COPY --from=build /out/loki /usr/bin/loki
COPY config/loki/loki.yml /etc/loki/loki.yml
USER 10001
CMD ["-config.file=/etc/loki/loki.yml"]
