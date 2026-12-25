# syntax=docker/dockerfile:1
# Rebuilt from source: upstream v3.16.0 links golang.org/x/net v0.61.0 (CVE-2026-78661, HIGH).
# Go 1.27.5 and x/net v0.64.0 fix CVE-2026-97044/97047/97048/97049/97050/97053 (HIGH).
# The web UI is the release's prebuilt tarball (checksum from the release's sha256sums.txt),
# embedded the same way upstream does (scripts/compress_assets.sh + builtinassets tag).
# Drop this stage once an upstream release ships the fixed module (check with trivy).
FROM public.ecr.aws/docker/library/golang:1.27.5-alpine3.24 AS build
ARG PROMETHEUS_VERSION=v3.16.0
RUN apk add --no-cache bash=~5 git=~2
WORKDIR /src
RUN git clone --depth 1 --branch "${PROMETHEUS_VERSION}" https://github.com/prometheus/prometheus.git .
ADD --checksum=sha256:000a45231f6dd22a5703218aad3ee11da125c8a44d1824a27670416c07531001 \
    https://github.com/prometheus/prometheus/releases/download/v3.16.0/prometheus-web-ui-3.16.0.tar.gz /tmp/ui.tgz
RUN mkdir /tmp/ui && tar -xzf /tmp/ui.tgz -C /tmp/ui \
 && PREBUILT_ASSETS_STATIC_DIR=/tmp/ui/static scripts/compress_assets.sh
RUN go get golang.org/x/net@v0.64.0 && go mod tidy
RUN for b in prometheus promtool; do \
      CGO_ENABLED=0 go build -trimpath -buildvcs=false -tags netgo,builtinassets \
        -ldflags "-s -w -X github.com/prometheus/common/version.Version=${PROMETHEUS_VERSION#v} \
                  -X github.com/prometheus/common/version.Branch=HEAD" \
        -o /out/$b ./cmd/$b || exit 1; \
    done

# Config is baked in: a config change is a new image tag, so rollback = previous tag.
FROM ghcr.io/prometheus/prometheus:v3.16.0
COPY --from=build /out/prometheus /out/promtool /bin/
COPY config/prometheus/ /etc/prometheus/
USER 65534:65534
HEALTHCHECK --interval=30s --timeout=5s --start-period=30s --retries=3 \
  CMD ["wget", "-q", "-O", "/dev/null", "http://127.0.0.1:9090/-/ready"]
