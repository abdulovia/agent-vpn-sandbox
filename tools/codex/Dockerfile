# syntax=docker/dockerfile:1
# Codex CLI on the base image, pinned by the lockfile. The build context is
# the root of the repository (see .dockerignore).
ARG BASE_TAG
FROM avs/base:${BASE_TAG}

USER root

# Every package with the integrity that npm recorded for it, so the registry
# cannot substitute a different tarball; no install scripts run.
COPY tools/codex/package.json tools/codex/package-lock.json /opt/tool/
RUN cd /opt/tool && npm ci --omit=dev --no-audit --no-fund --ignore-scripts \
 && ln -s /opt/tool/node_modules/.bin/codex /usr/local/bin/codex \
 && npm cache clean --force \
 && codex --version

ENV CODEX_HOME=/home/dev/.codex
COPY tools/codex/config.toml /etc/avs/codex/config.toml
COPY tools/codex/entrypoint.d-codex-config.sh /etc/avs/entrypoint.d/codex-config.sh

USER 501:20
CMD ["codex"]
