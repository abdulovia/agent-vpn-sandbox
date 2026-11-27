# Security policy

agent-vpn-sandbox exists for one security claim: the agent's traffic leaves only through the exit server, and never through the computer's own address. A report that shows otherwise is the most valuable report there is.

## Supported versions

| Version | Supported |
|---|---|
| 0.1.x | yes |
| older | no |

## Reporting a vulnerability

Use GitHub's private vulnerability reporting for this repository (the **Report a vulnerability** button under *Security*), or a security advisory. Please do not open a public issue for a vulnerability.

What helps most: the version (`git rev-parse HEAD`), the platform and the Docker version, the exit server's kind (not its address or credentials), the exact steps, and what the outside world answered. **Never include your real address, your profile or a tool's token.** Observed addresses are best redacted in a report the way the logs redact them.

## What is in scope

- Any way for a process inside the sandbox to reach the network without going through the exit server: the firewall rule bypassed, a route out of the namespace, DNS outside the hijack.
- Any fallback to a direct connection when the tunnel is down.
- A way for the sandbox's process to read or write outside the project directory and the home volume on the host, or to gain privileges in the container.
- A credential reaching a log, a status output, or a file outside the profile's storage.
- A supply-chain problem in how an image is built.

## What is out of scope

- A kernel, Docker or VM escape: those are vulnerabilities of those projects, and belong there.
- The exit server: it is the user's own.
- What an agent does with the access it legitimately has: the project directory, its own account, the network through the exit. The sandbox controls where the traffic leaves from, not what the agent sends.
- Making traffic look like something else, for a provider's antifraud systems: see [the threat model](docs/threat-model.md).

## Response

A report is acknowledged within seven days, and a fix or an assessment within thirty, as a rule. reporters are credited in the release notes unless they prefer not to be.
