# Built on the host from Tailscale's own source; no third-party derper image.
ARG DERPER_GO_VERSION=1.26.1
FROM golang:${DERPER_GO_VERSION}-alpine AS build
ARG DERPER_VERSION
RUN test -n "$DERPER_VERSION" \
    && CGO_ENABLED=0 GOTOOLCHAIN=local go install "tailscale.com/cmd/derper@v${DERPER_VERSION}"

FROM alpine:3.23
ARG DERPER_UID=10001
RUN adduser -D -H -u "${DERPER_UID}" derper \
    && mkdir -p /var/lib/derper \
    && chown derper:derper /var/lib/derper
COPY --from=build /go/bin/derper /usr/local/bin/derper
USER derper
ENTRYPOINT ["/usr/local/bin/derper"]
