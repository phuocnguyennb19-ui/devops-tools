# syntax=docker/dockerfile:1
# CVE fixes on top of grafana/grafana:13.3.3 (README "Images and CVEs"):
# - grafana binary: rebuilt from the v13.3.3 tag with github.com/openfga/openfga v1.23.0
#   (CVE-2026-137181; upstream main already pins v1.23.0).
#   Go 1.27.5 and x/net v0.64.0 fix CVE-2026-97044/97047/97048/97049/97050/97053 (HIGH).
# - Loki / Prometheus / Tempo datasource plugins stay upstream: they are signed (MANIFEST.txt holds the
#   SHA-256 of every file), and a rebuilt backend binary makes Grafana refuse them ("modified signature").
#   The six CVEs above stay open in them (Go 1.27.3) until Grafana Labs ships rebuilt plugins.
# - Bundled datasource plugins this stack does not use are removed (they carried the other CVEs).
#   To use one, drop it from UNUSED_PLUGINS and rescan. Preinstall is off, or Grafana downloads them again at startup.
# Drop each build stage once upstream ships the fixed modules (check with trivy).

FROM public.ecr.aws/docker/library/golang:1.27.5-alpine3.24 AS grafana
ARG GRAFANA_VERSION=v13.3.3
RUN apk add --no-cache bash=~5 git=~2 make=~4
WORKDIR /src
RUN git clone --depth 1 --branch "${GRAFANA_VERSION}" https://github.com/grafana/grafana.git .
# openfga >= 1.19 adds Level() to its Logger interface: apply upstream's own change to the Zanzana
# logger (grafana commit a3111f0d76, #138663). The later bump to 1.23.0 (#139301) is go.mod only.
RUN git fetch -q --depth 2 origin a3111f0d76ba711c7c0bbeab9dc3cdad22ce1199 \
 && git diff a3111f0d76ba711c7c0bbeab9dc3cdad22ce1199~1 a3111f0d76ba711c7c0bbeab9dc3cdad22ce1199 \
      -- pkg/services/authz/zanzana/logger/logger.go > /tmp/openfga-logger.patch \
 && git apply /tmp/openfga-logger.patch
RUN go get github.com/openfga/openfga@v1.23.0 golang.org/x/net@v0.64.0 && go work sync
RUN CGO_ENABLED=0 make build-go GO_BUILD_TAGS=oss WIRE_TAGS=oss \
      BUILD_VERSION="${GRAFANA_VERSION#v}" COMMIT_SHA="${GRAFANA_VERSION}" BUILD_BRANCH=HEAD \
 && mkdir /out && cp bin/grafana /out/grafana

FROM grafana/grafana:13.3.3
USER 0
# Picks up Alpine security fixes (openssl, busybox) released after the upstream image was built.
ARG UNUSED_PLUGINS="cloudwatch elasticsearch grafana-postgresql-datasource grafana-pyroscope-datasource influxdb jaeger mssql mysql opentsdb stackdriver zipkin"
RUN apk upgrade --no-cache \
 && for p in ${UNUSED_PLUGINS}; do rm -rf "/usr/share/grafana/data/plugins-bundled/$p"; done
ENV GF_PLUGINS_PREINSTALL_DISABLED=true
COPY --from=grafana /out/grafana /usr/share/grafana/bin/grafana
COPY config/grafana/grafana.ini /etc/grafana/grafana.ini
COPY config/grafana/provisioning/ /etc/grafana/provisioning/
COPY config/grafana/dashboards/ /var/lib/grafana-dashboards/
USER 472
HEALTHCHECK --interval=30s --timeout=5s --start-period=60s --retries=3 \
  CMD ["wget", "-q", "-O", "/dev/null", "http://127.0.0.1:3000/api/health"]
