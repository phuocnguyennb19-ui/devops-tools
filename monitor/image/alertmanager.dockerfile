# syntax=docker/dockerfile:1
# Rebuilt from source: upstream v0.35.1 links golang.org/x/net v0.61.0 (CVE-2026-78661, HIGH).
# Go 1.27.5 and x/net v0.64.0 fix CVE-2026-97044/97047/97048/97049/97050/97053 (HIGH).
# The web UI (ui/app/dist, go:embed) is the release's prebuilt tarball, checksum from the
# release's sha256sums.txt. Drop this stage once an upstream release ships the fixed module.
FROM public.ecr.aws/docker/library/golang:1.27.5-alpine3.24 AS build
ARG ALERTMANAGER_VERSION=v0.35.1
RUN apk add --no-cache git=~2
WORKDIR /src
RUN git clone --depth 1 --branch "${ALERTMANAGER_VERSION}" https://github.com/prometheus/alertmanager.git .
ADD --checksum=sha256:c1d5fc13bcfe8acac52993ce77378f60507c04a933182feb99524f948d6b1dd4 \
    https://github.com/prometheus/alertmanager/releases/download/v0.35.1/alertmanager-web-ui-0.35.1.tar.gz /tmp/ui.tgz
RUN tar -xzf /tmp/ui.tgz -C ui/app
RUN go get golang.org/x/net@v0.64.0 && go mod tidy
RUN for b in alertmanager amtool; do \
      CGO_ENABLED=0 go build -trimpath -buildvcs=false -tags netgo \
        -ldflags "-s -w -X github.com/prometheus/common/version.Version=${ALERTMANAGER_VERSION#v} \
                  -X github.com/prometheus/common/version.Branch=HEAD" \
        -o /out/$b ./cmd/$b || exit 1; \
    done

FROM ghcr.io/prometheus/alertmanager:v0.35.1
COPY --from=build /out/alertmanager /out/amtool /bin/
COPY config/alertmanager/ /etc/alertmanager/
COPY --chmod=0555 image/alertmanager-entrypoint.sh /usr/local/bin/alertmanager-entrypoint
USER 65534:65534
HEALTHCHECK --interval=30s --timeout=5s --start-period=15s --retries=3 \
  CMD ["wget", "-q", "-O", "/dev/null", "http://127.0.0.1:9093/-/ready"]
ENTRYPOINT ["/usr/local/bin/alertmanager-entrypoint"]
