# syntax=docker/dockerfile:1
# Goose on the base image, pinned by the lockfile. The build context is the
# root of the repository (see .dockerignore).
ARG BASE_TAG
FROM avs/base:${BASE_TAG}

USER root

# No keyring daemon in the container: Goose keeps its secrets in a file in its
# home. Its telemetry is off, whatever its configure would ask.
ENV GOOSE_DISABLE_KEYRING=1 GOOSE_TELEMETRY_OFF=1

# Every package with the integrity that npm recorded for it, so the registry
# cannot substitute a different tarball; no install scripts run — Goose's
# packages have none. The command is linked to the platform package's binary.
COPY tools/goose/package.json tools/goose/package-lock.json /opt/tool/
RUN cd /opt/tool && npm_config_cache=/tmp/npm-cache npm ci --omit=dev --no-audit --no-fund --ignore-scripts \
 && case "$(uname -m)" in aarch64) arch=arm64 ;; x86_64) arch=x64 ;; *) echo "unsupported architecture" >&2; exit 1 ;; esac \
 && ln -s "/opt/tool/node_modules/@aaif/goose-binary-linux-$arch/bin/goose" /usr/local/bin/goose \
 && rm -rf /tmp/npm-cache

# Started once as the user the container runs as. Goose sets up its log file
# under HOME before it reads its arguments, and panics where HOME cannot be
# written; the check runs with a home of its own, so that nothing of the build
# is left in the home a fresh volume inherits.
USER 501:20
RUN HOME=/tmp/goose-home goose --version && rm -rf /tmp/goose-home

CMD ["goose"]
