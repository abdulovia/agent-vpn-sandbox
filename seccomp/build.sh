#!/usr/bin/env bash
# Builds seccomp/userns.json from Docker's default profile.
#
# userns.json = Docker's default profile for the Engine shipped with Docker
# Desktop 4.38.0 (v27.5.1, vendored verbatim in vendor/) plus the one thing a
# tool's own command sandbox needs: unprivileged user namespaces (Codex CLI
# and Claude Code build theirs on bubblewrap). Concretely:
#   - clone/unshare are allowed when CLONE_NEWUSER (0x10000000) is set, so the
#     new namespaces are always owned by an unprivileged user namespace;
#   - mount, umount, umount2 and pivot_root are allowed outright; without
#     CAP_SYS_ADMIN they only succeed inside such a nested user namespace.
# Everything else in the default profile is left as is.
#
# The launcher passes this file to every tool container explicitly and never
# relies on the daemon's default, which Docker Desktop reports as "unconfined".
#
# Usage: seccomp/build.sh   (needs jq; run from the repository root)
set -euo pipefail
cd "$(dirname "$0")/.."

src=vendor/seccomp/moby-v27.5.1-default.json
out=seccomp/userns.json

jq '.syscalls = ([
  {
    "names": ["mount", "umount", "umount2", "pivot_root"],
    "action": "SCMP_ACT_ALLOW"
  },
  {
    "names": ["clone", "unshare"],
    "action": "SCMP_ACT_ALLOW",
    "args": [
      {"index": 0, "value": 268435456, "valueTwo": 268435456, "op": "SCMP_CMP_MASKED_EQ"}
    ]
  }
] + .syscalls)' "$src" > "$out"

echo "wrote $out ($(wc -c < "$out" | tr -d ' ') bytes, $(jq '.syscalls | length' "$out") rule groups)"
