# syntax=docker/dockerfile:1
# Claude Code on the base image, pinned by the lockfile. The build context is
# the root of the repository (see .dockerignore).
ARG BASE_TAG
FROM avs/base:${BASE_TAG}

USER root

# The version is the lockfile's; the image is read-only.
ENV DISABLE_AUTOUPDATER=1

# socat, for the tool's own command sandbox. That sandbox needs bubblewrap,
# which the base image has, and this, which carries the HTTP and SOCKS bridges
# a sandboxed command reaches its allowed domains through. With one of the two
# missing, a setting that enables the sandbox leaves the commands unsandboxed,
# and only `claude sandbox status` says so.
RUN apt-get update && apt-get install -y --no-install-recommends socat \
 && rm -rf /var/lib/apt/lists/*

# Every package with the integrity that npm recorded for it, so the registry
# cannot substitute a different tarball; no install scripts run. Claude Code's
# postinstall only copies the native binary of its platform package over a
# placeholder, so the command is linked to that binary directly.
COPY tools/claude/package.json tools/claude/package-lock.json /opt/tool/
RUN cd /opt/tool && npm_config_cache=/tmp/npm-cache npm ci --omit=dev --no-audit --no-fund --ignore-scripts \
 && case "$(uname -m)" in aarch64) arch=arm64 ;; x86_64) arch=x64 ;; *) echo "unsupported architecture" >&2; exit 1 ;; esac \
 && ln -s "/opt/tool/node_modules/@anthropic-ai/claude-code-linux-$arch/claude" /usr/local/bin/claude \
 && rm -rf /tmp/npm-cache

# Started once as the user the container runs as: what it writes under HOME
# belongs to that user, and a fresh home volume inherits it.
USER 501:20
RUN claude --version

CMD ["claude"]
