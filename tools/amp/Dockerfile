# syntax=docker/dockerfile:1
# Amp on the base image, pinned by the lockfile. The build context is the root
# of the repository (see .dockerignore).
ARG BASE_TAG
FROM avs/base:${BASE_TAG}

USER root

# The version is the lockfile's; the image is read-only. The check for a newer
# one, which would install it in place, is off.
ENV AMP_SKIP_UPDATE_CHECK=1

# Every package with the integrity that npm recorded for it, so the registry
# cannot substitute a different tarball; no install scripts run. Amp's
# postinstall only links the binary of its platform package over a placeholder,
# so the command is linked to that binary directly.
COPY tools/amp/package.json tools/amp/package-lock.json /opt/tool/
RUN cd /opt/tool && npm_config_cache=/tmp/npm-cache npm ci --omit=dev --no-audit --no-fund --ignore-scripts \
 && case "$(uname -m)" in aarch64) arch=arm64 ;; x86_64) arch=x64 ;; *) echo "unsupported architecture" >&2; exit 1 ;; esac \
 && ln -s "/opt/tool/node_modules/@ampcode/cli-linux-$arch/amp" /usr/local/bin/amp \
 && rm -rf /tmp/npm-cache

# Started once as the user the container runs as: what it writes under HOME
# belongs to that user, and a fresh home volume inherits it.
USER 501:20
RUN amp --version

CMD ["amp"]
