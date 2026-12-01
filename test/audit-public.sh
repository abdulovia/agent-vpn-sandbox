#!/usr/bin/env bash
# Looks through the files that would be published for anything personal or
# secret: home paths, public addresses, keys, fingerprints, e-mail addresses.
# And for the names of the companies behind the tools, which belong in the
# tools' own files and nowhere else. Prints where and what kind, never the
# value. Exit code 1 when something is found. Set AVS_EXPECT_V4 and _V6 to
# look for those addresses too.
#
# Placeholders are known and skipped: documentation ranges (192.0.2.0/24,
# 198.51.100.0/24, 203.0.113.0/24, 2001:db8::/32), the nil and all-f UUIDs,
# runs of one repeated character, and the well-known resolvers the sandbox
# talks to on purpose. This script itself is not audited: its patterns match
# them.
set -uo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.." || exit 1
TMPDIR="${TMPDIR:-/tmp}"   # not set on every Linux

if git rev-parse --git-dir >/dev/null 2>&1; then
  list=$(git ls-files; git ls-files --others --exclude-standard)
else
  list=$(find . -path ./.git -prune -o -path ./test/scratch -prune -o -type f -print | sed 's|^\./||')
fi
files=()
while IFS= read -r f; do
  [ -n "$f" ] && [ "$f" != "test/audit-public.sh" ] && files+=("$f")
done <<< "$list"
# Nothing here may wait on a terminal: an empty list is an error, not a grep on stdin.
exec </dev/null
[ "${#files[@]}" -gt 0 ] || { echo "no files to audit" >&2; exit 1; }

PLACEHOLDER='(.)\1{30}'   # thirty-one or more identical characters in a row
NIL_UUID='(00000000|ffffffff)-(0000|ffff)-(0000|ffff)-(0000|ffff)-(0000|ffff){3}|00000000-0000-4000-8000-000000000000'
KNOWN_SERVICE_IPS='1\.1\.1\.1|1\.0\.0\.1|8\.8\.8\.8|8\.8\.4\.4|9\.9\.9\.9'
# Where a tool's package, its login page and its installer may name their maker.
TOOL_FILES='^tools/[a-z0-9-]+/(package(-lock)?\.json|Dockerfile|tool\.sh):'

found=0
report() { # LABEL FILE:LINE
  printf '  %-22s %s\n' "$1" "$2"
  found=$((found + 1))
}
lines() { # LABEL, then file:line on stdin
  local label="$1" l
  while IFS= read -r l; do [ -n "$l" ] && report "$label" "$l"; done
}
hits() { # LABEL REGEX [EXCLUDE-REGEX]  — the exclusion is applied to the content
  local label="$1" re="$2" ex="${3:-}" loc
  loc=$(grep -nIE "$re" "${files[@]}" 2>/dev/null)
  [ -n "$ex" ] && loc=$(printf '%s\n' "$loc" | grep -vE "$ex")
  lines "$label" <<< "$(printf '%s\n' "$loc" | cut -d: -f1,2 | sort -u)"
}

echo "auditing ${#files[@]} files"

hits "home path" '(/Users/|/home/)[A-Za-z0-9._-]+' '/home/dev'

# Public IPv4: everything outside private, loopback, link-local, multicast,
# documentation-only ranges and the well-known resolvers the sandbox uses.
ips=$(grep -nIEo '\b([0-9]{1,3}\.){3}[0-9]{1,3}\b' "${files[@]}" 2>/dev/null \
  | grep -vE ':(10|127|169\.254|172\.(1[6-9]|2[0-9]|3[01])|192\.168|192\.0\.2|198\.51\.100|203\.0\.113|22[4-9]|23[0-9]|255)\.[0-9.]*$' \
  | grep -vE ":($KNOWN_SERVICE_IPS|0\.0\.0\.0)$" | cut -d: -f1,2 | sort -u)
lines "public IPv4" <<< "$ips"

# 2000::/3: the first group is four hex digits starting with 2 or 3
v6=$(grep -nIEo '\b[23][0-9a-f]{3}(:[0-9a-f]{0,4}){1,7}\b' "${files[@]}" 2>/dev/null \
  | grep -vE ':(2001:0?[dD][bB]8|2606:4700:4700|2001:4860)[0-9a-f:]*$' | cut -d: -f1,2 | sort -u)
lines "global IPv6" <<< "$v6"

hits "UUID" '[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}' "$NIL_UUID"
hits "base64url key (43)" '\b[A-Za-z0-9_-]{43}\b' "sha512-|\"integrity\"|$PLACEHOLDER"
hits "host key fingerprint" 'SHA256:[A-Za-z0-9+/]{43}' "$PLACEHOLDER"
hits "e-mail address" '[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}' 'example\.(com|org|net)|users\.noreply\.github\.com'
hits "private key block" 'BEGIN [A-Z ]*PRIVATE KEY'
hits "a company's name" '\b(openai|anthropic)\b' "$TOOL_FILES"

tmp="$(mktemp "${TMPDIR%/}/avs-audit.XXXXXX")"
for v in "${AVS_EXPECT_V4:-}" "${AVS_EXPECT_V6:-}"; do
  [ -n "$v" ] || continue
  grep -nIF -- "$v" "${files[@]}" 2>/dev/null | cut -d: -f1,2 | sort -u > "$tmp"
  lines "the exit address" < "$tmp"
done
rm -f "$tmp"

if [ "$found" -eq 0 ]; then echo "CLEAN: nothing personal or secret found"; else echo "FOUND: $found location(s) to review"; fi
exit $(( found > 0 ? 1 : 0 ))
