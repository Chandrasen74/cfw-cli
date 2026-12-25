# Contributing

Thanks for your interest in cfw.

## Getting started

1. Clone the repository and create a branch for your change.
2. Make focused, well-described commits.
3. If your change affects behavior or setup, update the README or relevant docs.
4. Open a pull request describing the change, motivation, and how it was tested.

## Prerequisites

- PowerShell 7+ (`pwsh`) on Linux and macOS; Windows PowerShell 5.1+ on Windows.
- Cloudflare WARP installed (or let `cfw` install it on first run).
- Python 3 (optional, for `opencode.db` purge testing).

## Development notes

- cfw is a PowerShell CLI. Keep changes scoped; prefer separate PRs for unrelated fixes.
- Do not commit secrets, API keys, tokens, or personal data.
- Keep scripts as UTF-8 with BOM and CRLF line endings.
- No em dashes in outgoing text.

## Tests

Run the parse check and read-only smoke tests before opening a PR:

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File cfw.ps1 --help
powershell.exe -NoProfile -ExecutionPolicy Bypass -File cfw.ps1 status
```

Both must exit 0. Do not run `enable`, `disable`, `rotate`, or `clear-identity` against a real profile in a PR; use a sandboxed copy with redirected `HOME` and `CFW_DATA_DIR`.

## Reporting issues

Please use the issue templates and include reproduction steps, OS, PowerShell version, and relevant output (with sensitive data removed). For security vulnerabilities, follow [SECURITY.md](SECURITY.md) instead of opening a public issue. See [PRIVACY.md](PRIVACY.md) for what cfw stores and sends.