# syntax=docker/dockerfile:1
# Codex CLI on the base image, pinned by the lockfile. The build context is
# the root of the repository (see .dockerignore).
ARG BASE_TAG
FROM avs/base:${BASE_TAG}

USER root

# Every package with the integrity that npm recorded for it, so the registry
# cannot substitute a different tarball; no install scripts run. npm's cache
# goes to /tmp: nothing may be left under HOME that belongs to root.
COPY tools/codex/package.json tools/codex/package-lock.json /opt/tool/
RUN cd /opt/tool && npm_config_cache=/tmp/npm-cache npm ci --omit=dev --no-audit --no-fund --ignore-scripts \
 && ln -s /opt/tool/node_modules/.bin/codex /usr/local/bin/codex \
 && rm -rf /tmp/npm-cache

ENV CODEX_HOME=/home/dev/.codex
COPY tools/codex/config.toml /etc/avs/codex/config.toml
COPY tools/codex/entrypoint.d-codex-config.sh /etc/avs/entrypoint.d/codex-config.sh

# Started once as the user the container runs as: what it writes under HOME
# belongs to that user, and a fresh home volume inherits it.
USER 501:20
RUN codex --version

CMD ["codex"]
