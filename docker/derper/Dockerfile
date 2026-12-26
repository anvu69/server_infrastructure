# Runtime image only. The playbook compiles derper from Tailscale's own source
# (go install tailscale.com/cmd/{derper,tailscale}@v<version>) in a CPU/RAM-capped
# golang container and leaves the binary in build/<version>/; no
# third-party derper image is used.
FROM alpine:3.23
ARG DERPER_VERSION
ARG DERPER_UID=10001
RUN adduser -D -H -u "${DERPER_UID}" derper \
    && mkdir -p /var/lib/derper \
    && chown derper:derper /var/lib/derper
COPY build/${DERPER_VERSION}/derper build/${DERPER_VERSION}/tailscale /usr/local/bin/
USER derper
ENTRYPOINT ["/usr/local/bin/derper"]
