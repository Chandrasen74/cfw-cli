# Security Policy

## Supported versions

Only the latest published release receives security fixes. The current supported release is v1.2.0. If you find a problem in an older release, please upgrade to the latest release first and report against that version if it still reproduces.

## Reporting a vulnerability

Please report vulnerabilities privately through GitHub Private Vulnerability Reporting:

https://github.com/Chandrasen74/cfw-cli/security/advisories/new

Do not open a public issue for a security vulnerability. There is no monitored personal email address for security reports; use the GitHub form above.

When reporting, include:

- Affected cfw version (and the commit or release tag)
- Operating system and PowerShell version (`$PSVersionTable`)
- Steps to reproduce, and the impact you observed
- Whether WARP, OpenCode, or Python were involved

Redact secrets and personal data before reporting: remove API keys, endpoint URLs with credentials, the contents of `auth.json`, `opencode.db`, `egress.json`, any files under `backups/`, and anything that identifies you or other people. If a log or screenshot contains a token or key, do not attach it; describe the redacted symptom instead.

## What to expect

cfw is maintained by an individual developer, so there is no guaranteed response time and no bug bounty. Reports are handled on a best-effort basis:

1. The report is acknowledged and assessed.
2. Confirmed issues are fixed in the latest release line and described in the release notes (without exploit details that would endanger unpatched users).
3. Reporters are credited in the advisory if they wish.

Please allow reasonable time for a fix before disclosing details publicly.

## Scope notes

- cfw runs locally with your user permissions. It never elevates privileges on its own. On Linux it may invoke `sudo` only for the optional WARP install command, and only after you confirm.
- `rotate` and `clear-identity` modify `auth.json` and `opencode.db` under your OpenCode data directory. Timestamped backups are written to `%APPDATA%\cfw-code\backups` (Windows), `$XDG_CONFIG_HOME/cfw-code/backups` or `~/.config/cfw-code/backups` (Linux/macOS) before any change.
- `CFW_WARP_CLI`, `CFW_DATA_DIR`, and `CFW_ENGINE_HOME` are trusted environment overrides. Pointing them at attacker-controlled paths is out of scope.
- WARP itself, OpenCode itself, Python, and curl are out of scope for this project; report issues to their maintainers.
- Reports involving malicious input files (for example a tampered `opencode.db`) are in scope for how cfw parses and purges them, not for the upstream tools.

## Public issues

Non-security bugs can be reported as normal GitHub issues. Keep secrets and personal data out of public issues and screenshots.
