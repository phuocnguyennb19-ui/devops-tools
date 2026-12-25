# syntax=docker/dockerfile:1
# Rebuilt from source: upstream 3.1.2 ships Go 1.27.4 and x/net v0.62.0.
# Go 1.27.5 and x/net v0.64.0 fix CVE-2026-97044/97047/97048/97049/97050/97053 (HIGH).
# The OpenTelemetry collector set goes from v0.153 to v0.165/v1.71 (GHSA-vf52-ppm4-c35w, HIGH). It has to move
# as a whole, contrib modules included, and two receiver configs no longer embed their fields (shim.go).
# Drop this stage once an upstream release ships the fixed versions (check with trivy).
FROM public.ecr.aws/docker/library/golang:1.27.5-alpine3.24 AS build
ARG TEMPO_VERSION=v3.1.2
RUN apk add --no-cache git=~2
WORKDIR /src
RUN git clone --depth 1 --branch "${TEMPO_VERSION}" https://github.com/grafana/tempo.git .
RUN C=github.com/open-telemetry/opentelemetry-collector-contrib \
 && mods=$(awk -v C="$C" ' \
      $1 ~ /^go.opentelemetry.io\/collector/ && $1 !~ /semconv/ { \
        print $1 "@" (($2 ~ /^v1\./ || $1 ~ /config(grpc|http)$/) ? "v1.71.0" : "v0.165.0") } \
      index($1, C "/") == 1 && $1 != C "/pkg/pdatautil" { \
        print $1 "@" ($1 == C "/pkg/ottl" ? "v1.4.0" : "v0.165.0") }' go.mod) \
 && go get golang.org/x/net@v0.64.0 $mods \
 && sed -i -e 's/zipkinRecvCfg\.IncludeMetadata/zipkinRecvCfg.ServerConfig.IncludeMetadata/' \
           -e 's/jaegerRecvCfg\.ThriftHTTP/jaegerRecvCfg.Protocols.ThriftHTTP/g' \
           modules/distributor/receiver/shim.go \
 && go mod tidy \
 && go mod vendor
# -buildvcs=false: the edited go.mod would stamp a "v0.0.0-...+dirty" module version that scanners
# compare as older than 2.x; the version then comes from -X main.Version instead.
RUN CGO_ENABLED=0 go build -mod vendor -trimpath -buildvcs=false \
      -ldflags "-s -w -X main.Version=${TEMPO_VERSION#v}" \
      -o /out/tempo ./cmd/tempo

# Distroless upstream image: no shell/wget, so health is up{job="tempo"} in Prometheus.
FROM grafana/tempo:3.1.2
COPY --from=build /out/tempo /tempo
COPY config/tempo/tempo.yaml /etc/tempo/tempo.yaml
USER 10001:10001
CMD ["-target=all", "-config.file=/etc/tempo/tempo.yaml"]
