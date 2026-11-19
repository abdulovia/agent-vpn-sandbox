# syntax=docker/dockerfile:1
# GitHub Copilot CLI on the base image, pinned by the lockfile. The build
# context is the root of the repository (see .dockerignore).
ARG BASE_TAG
FROM avs/base:${BASE_TAG}

USER root

# The version is the lockfile's; the image is read-only.
ENV COPILOT_AUTO_UPDATE=false

# Every package with the integrity that npm recorded for it, so the registry
# cannot substitute a different tarball; no install scripts run. npm's cache
# goes to /tmp: nothing may be left under HOME that belongs to root.
COPY tools/copilot/package.json tools/copilot/package-lock.json /opt/tool/
RUN cd /opt/tool && npm_config_cache=/tmp/npm-cache npm ci --omit=dev --no-audit --no-fund --ignore-scripts \
 && ln -s /opt/tool/node_modules/.bin/copilot /usr/local/bin/copilot \
 && rm -rf /tmp/npm-cache

# Started once as the user the container runs as: what it writes under HOME
# belongs to that user, and a fresh home volume inherits it.
USER 501:20
RUN copilot --version

CMD ["copilot"]
