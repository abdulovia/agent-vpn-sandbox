# syntax=docker/dockerfile:1
# Gemini CLI on the base image, pinned by the lockfile. The build context is the
# root of the repository (see .dockerignore).
ARG BASE_TAG
FROM avs/base:${BASE_TAG}

USER root

# Every package with the integrity that npm recorded for it, so the registry
# cannot substitute a different tarball; no install scripts run.
COPY tools/gemini/package.json tools/gemini/package-lock.json /opt/tool/
RUN cd /opt/tool && npm ci --omit=dev --no-audit --no-fund --ignore-scripts \
 && ln -s /opt/tool/node_modules/.bin/gemini /usr/local/bin/gemini \
 && npm cache clean --force \
 && gemini --version

USER 501:20
CMD ["gemini"]
