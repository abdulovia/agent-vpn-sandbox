# syntax=docker/dockerfile:1
# The WireGuard peer of test/ci.sh where the peer cannot be the host itself
# (Docker Desktop): Alpine with the tools, and the two scripts. Built by
# test/ci.sh; the build context is this directory.
FROM alpine:3.22@sha256:49340b346798875b5592e5d420241f2f9cfba5f47e62ebb1446a1b34734e898f
RUN apk add --no-cache iptables python3 wireguard-tools
COPY wg-peer.sh echo.py /peer/
