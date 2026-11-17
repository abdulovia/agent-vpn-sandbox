# syntax=docker/dockerfile:1
# GitHub Copilot CLI on the base image, pinned by the lockfile. The build context is the
# root of the repository (see .dockerignore).
ARG BASE_TAG
FROM avs/base:${BASE_TAG}

USER root

# The version is the lockfile's; the image is read-only.
ENV COPILOT_AUTO_UPDATE=false

# Every package with the integrity that npm recorded for it, so the registry
# cannot substitute a different tarball; no install scripts run.
COPY tools/copilot/package.json tools/copilot/package-lock.json /opt/tool/
RUN cd /opt/tool && npm ci --omit=dev --no-audit --no-fund --ignore-scripts \
 && ln -s /opt/tool/node_modules/.bin/copilot /usr/local/bin/copilot \
 && npm cache clean --force \
 && copilot --version

USER 501:20
CMD ["copilot"]
