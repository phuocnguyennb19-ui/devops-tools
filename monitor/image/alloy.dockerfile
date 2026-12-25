# syntax=docker/dockerfile:1
# Rebuilt from source: upstream v1.23.0 links golang.org/x/net v0.63.0 (CVE-2026-97044, CVE-2026-97047, HIGH).
# v1.23.0 already has the fixed OpenTelemetry modules (GHSA-vf52-ppm4-c35w). Same steps as upstream's
# Dockerfile: its build image has the Node and systemd headers (journal support) the build needs.
# Drop the build stage once an upstream release ships the fixed module (check with trivy).
FROM grafana/alloy-build-image:v0.1.40@sha256:475ef033a339fd7974a9772965d1fddbaf7288aa71e8d95ce0ee7280a2dbd501 AS build
ARG ALLOY_VERSION=v1.23.0
ENV GOTOOLCHAIN=go1.27.5
WORKDIR /src
RUN git clone --depth 1 --branch "${ALLOY_VERSION}" https://github.com/grafana/alloy.git .
RUN cd internal/web/ui && npm ci --no-audit --no-fund && npm run build
# The binary is built from the collector/ module, which has its own go.mod.
RUN go get golang.org/x/net@v0.64.0 && cd collector && go get golang.org/x/net@v0.64.0
RUN RELEASE_BUILD=1 VERSION="${ALLOY_VERSION}" SKIP_UI_BUILD=1 \
      GO_TAGS="netgo embedalloyui promtail_journal_enabled" make alloy

FROM grafana/alloy:v1.23.0
USER 0
# login/passwd (shadow): CVE-2026-150246 has no Ubuntu fix yet. Alloy never manages accounts, so the
# packages are removed; the alloy user stays in /etc/passwd.
RUN dpkg --purge --force-remove-essential --force-depends login passwd
COPY --from=build /src/build/alloy /bin/alloy
COPY config/alloy/config.alloy /etc/alloy/config.alloy
# Logs are read through docker-socket-proxy (API), not from host files, so Alloy needs no root.
USER 473:473
CMD ["run", "/etc/alloy/config.alloy", "--storage.path=/var/lib/alloy/data", "--server.http.listen-addr=0.0.0.0:12345", "--disable-reporting"]
