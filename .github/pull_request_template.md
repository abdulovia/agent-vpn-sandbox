<!-- Thank you. The security claim of this project is that the agent's traffic leaves only through the exit server; if this change could touch that, say how you know it does not. -->

## What this changes

<!-- The part (tunnel, launcher, tools, tests, docs) and what is different after it. -->

## Why

<!-- The problem, or the issue this closes: Closes #… -->

## How you know it works

<!-- The tests you ran, and what they printed. For the tunnel, the firewall, seccomp or the gates: the test that would have failed without this change. -->

## Checklist

- [ ] `test/lint.sh` passes
- [ ] no address, profile, token or personal path in the change (`test/audit-public.sh`)
- [ ] the docs say what changed, where a reader would look for it
