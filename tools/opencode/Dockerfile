# syntax=docker/dockerfile:1
# OpenCode on the base image, pinned by the lockfile. The build context is
# the root of the repository (see .dockerignore).
ARG BASE_TAG
FROM avs/base:${BASE_TAG}

USER root

# The version is the lockfile's; the image is read-only.
ENV OPENCODE_DISABLE_AUTOUPDATE=true

# No install scripts run. OpenCode's postinstall puts the native binary in
# place, so the command is linked to the platform package's binary directly.
COPY tools/opencode/package.json tools/opencode/package-lock.json /opt/tool/
RUN cd /opt/tool && npm_config_cache=/tmp/npm-cache npm ci --omit=dev --no-audit --no-fund --ignore-scripts \
 && case "$(uname -m)" in aarch64) arch=arm64 ;; x86_64) arch=x64 ;; *) echo "unsupported architecture" >&2; exit 1 ;; esac \
 && ln -s "/opt/tool/node_modules/opencode-linux-$arch/bin/opencode" /usr/local/bin/opencode \
 && rm -rf /tmp/npm-cache

USER 501:20
RUN opencode --version

CMD ["opencode"]
