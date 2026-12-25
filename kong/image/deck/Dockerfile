# syntax=docker/dockerfile:1.7

# decK rebuilt from the upstream tag with a patched Go toolchain and golang.org/x/net:
# kong/deck:v1.70.2 ships Go 1.27.4 and x/net 0.63.0 (8 CVEs, trivy 2026-12-09).
ARG GO_VERSION=1.27.5
ARG DECK_VERSION=v1.70.2

FROM golang:${GO_VERSION} AS build

ARG DECK_VERSION
ARG XNET_VERSION=v0.64.0

WORKDIR /src
RUN git clone --depth 1 --branch "${DECK_VERSION}" https://github.com/Kong/deck.git . \
 && go get "golang.org/x/net@${XNET_VERSION}" \
 && go mod tidy \
 && CGO_ENABLED=0 go build -trimpath -o /out/deck \
      -ldflags "-s -w -X github.com/kong/deck/cmd.VERSION=${DECK_VERSION}" .

# No shell, no package manager: only the static binary, CA bundle and an unprivileged UID.
FROM scratch

ARG DECK_VERSION
LABEL org.opencontainers.image.title="decK" \
      org.opencontainers.image.version="${DECK_VERSION}"

COPY --from=build /etc/ssl/certs/ca-certificates.crt /etc/ssl/certs/ca-certificates.crt
COPY --from=build /out/deck /usr/local/bin/deck

USER 65532:65532
ENV HOME=/tmp

ENTRYPOINT ["/usr/local/bin/deck"]
