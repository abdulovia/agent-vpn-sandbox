# syntax=docker/dockerfile:1
# agent-vpn-sandbox tunnel: sing-box on Alpine. The only extra tools are
# iptables, for the firewall; setpriv, to drop to sing-box's own user; and
# curl, to fetch the release. sing-box is pinned by version and by the sha256
# that GitHub publishes for each release asset; the base image by its digest.
# The build context is the root of the repository (see .dockerignore).
FROM alpine:3.22@sha256:49340b346798875b5592e5d420241f2f9cfba5f47e62ebb1446a1b34734e898f

ARG SINGBOX_VERSION=1.14.6
ARG SINGBOX_SHA256_ARM64=60c04cc75eabc33a5fa4ca48ec2a73b6276be7e2d295615cc16f516efaec0f8a
ARG SINGBOX_SHA256_AMD64=002ddb6a750f9de0b4d3b6bfc57e4df1e94a14462754e9f3475ed3d2df95f0ab

# iptables with both of its backends, the legacy one and the nftables one: the
# firewall that makes eth0 sing-box's alone, on whichever backend the host's
# kernel answers (avs-iptables picks it). jq: to read the profile. curl: the
# egress check, which is the image's healthcheck. setpriv: to run sing-box as
# its own user with ambient capabilities.
RUN apk add --no-cache ca-certificates curl iptables iptables-legacy jq setpriv

RUN set -eu; \
    case "$(uname -m)" in \
      aarch64) arch=arm64; sha="${SINGBOX_SHA256_ARM64}" ;; \
      x86_64)  arch=amd64; sha="${SINGBOX_SHA256_AMD64}" ;; \
      *) echo "unsupported architecture: $(uname -m)" >&2; exit 1 ;; \
    esac; \
    curl -fsSL --retry 3 -o /tmp/sing-box.tar.gz \
      "https://github.com/SagerNet/sing-box/releases/download/v${SINGBOX_VERSION}/sing-box-${SINGBOX_VERSION}-linux-${arch}-musl.tar.gz"; \
    echo "${sha}  /tmp/sing-box.tar.gz" | sha256sum -c - >/dev/null; \
    mkdir -p /tmp/sb && tar -xzf /tmp/sing-box.tar.gz -C /tmp/sb; \
    bin="$(find /tmp/sb -type f -name sing-box | head -n 1)"; \
    [ -n "$bin" ] || { echo "sing-box binary not found in the archive" >&2; exit 1; }; \
    install -m 0755 "$bin" /usr/local/bin/sing-box; \
    rm -rf /tmp/sb /tmp/sing-box.tar.gz; \
    sing-box version | head -n 1

COPY tunnel/entrypoint.sh /usr/local/bin/entrypoint.sh
COPY tunnel/avs-iptables /usr/local/bin/avs-iptables
# The egress check is one script for every image; the lists of the kinds of
# outbound and endpoint are one pair of files for the tunnel and the launcher.
COPY shared/egress-check.sh /usr/local/bin/healthcheck.sh
COPY shared/outbound-types /usr/local/lib/avs/outbound-types
COPY shared/endpoint-types /usr/local/lib/avs/endpoint-types
RUN chmod 0755 /usr/local/bin/entrypoint.sh /usr/local/bin/avs-iptables /usr/local/bin/healthcheck.sh

ENTRYPOINT ["/usr/local/bin/entrypoint.sh"]
