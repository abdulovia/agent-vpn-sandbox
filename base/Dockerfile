# syntax=docker/dockerfile:1
# agent-vpn-sandbox base image: Debian bookworm with the toolchains a coding
# agent needs. Every tool image is built FROM this one. It runs unprivileged,
# with the uid and gid the user has on the host, so nothing here may rely on
# root. The build context is the root of the repository (see .dockerignore).
FROM golang:1.27-bookworm@sha256:ce59b41415e2524ae99926fe1f37ce48ba8c194dcbd2a56a65436cdcefa2bd34

# Node is copied from the official image rather than installed from a
# third-party repository; npm brings npx with it.
COPY --from=node:22-bookworm-slim@sha256:be979e5523c76fa4d5ca4ebd3099078f220aa47ec39c48ad5b5df9314debd6eb \
     /usr/local/bin/node /usr/local/bin/node
COPY --from=node:22-bookworm-slim@sha256:be979e5523c76fa4d5ca4ebd3099078f220aa47ec39c48ad5b5df9314debd6eb \
     /usr/local/lib/node_modules /usr/local/lib/node_modules
RUN ln -s /usr/local/lib/node_modules/npm/bin/npm-cli.js /usr/local/bin/npm \
 && ln -s /usr/local/lib/node_modules/npm/bin/npx-cli.js /usr/local/bin/npx

# bubblewrap: tools that sandbox their own commands (Codex CLI, Claude Code)
# use the system bwrap when they can create user namespaces.
# libnss-wrapper: a passwd entry for a uid the image does not know.
# util-linux: unshare; iproute2: ip, for the project's own checks.
RUN apt-get update && apt-get install -y --no-install-recommends \
      bash build-essential bubblewrap ca-certificates curl git iproute2 jq less \
      libnss-wrapper openssh-client procps python3 python3-pip python3-venv ripgrep util-linux \
    && rm -rf /var/lib/apt/lists/*

# gid 20 is "dialout" in Debian and "staff" on a Mac; the name is cosmetic,
# the number is what makes mounted project files writable.
RUN groupmod -n dev dialout \
 && (getent passwd 501 >/dev/null || useradd -u 501 -g 20 -M -d /home/dev -s /bin/bash dev) \
 && mkdir -p /home/dev \
 && chown 501:20 /home/dev \
 # Writable by any uid a session may have. Docker creates the home volume from
 # this directory, with its ownership and mode; a session of another uid (any
 # Linux user that is not 501) could not write to its own home otherwise, and
 # no container can give the volume to the user after Docker has made it.
 && chmod 1777 /home/dev

# Everything a package manager writes lives in HOME: the golang image's /go
# and the global npm prefix belong to root, and the container never runs as root.
ENV HOME=/home/dev \
    LANG=C.UTF-8 \
    GOPATH=/home/dev/go \
    NPM_CONFIG_PREFIX=/home/dev/.npm-global \
    PATH=/usr/local/go/bin:/home/dev/.npm-global/bin:/home/dev/go/bin:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin

WORKDIR /host

COPY base/entrypoint.sh /usr/local/lib/avs/entrypoint.sh
# The egress check is one script for every image.
COPY shared/egress-check.sh /usr/local/lib/avs/egress-check.sh
RUN chmod 0755 /usr/local/lib/avs/*.sh

ENTRYPOINT ["/usr/local/lib/avs/entrypoint.sh"]
