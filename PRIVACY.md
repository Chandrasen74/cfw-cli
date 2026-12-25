# Privacy Policy

cfw runs entirely on your computer. It has no telemetry and never uploads files.

## What stays on your computer

- `egress.json` and the `backups/` folder in the cfw data directory (Windows: `%APPDATA%\cfw-code`; Linux/macOS: `$XDG_CONFIG_HOME/cfw-code` or `~/.config/cfw-code`).
- `auth.json` and `opencode.db` under your OpenCode data directory are read and modified only during `rotate` and `clear-identity`, and only after a backup is written.

## Network calls

During normal operation, cfw makes a `curl` egress probe to `https://cloudflare.com/cdn-cgi/trace` through the local WARP SOCKS5 proxy (`127.0.0.1:40000`). If you confirm WARP installation, the selected package manager may also contact its configured repositories.

## Backups

Backups contain tokens in plain JSON. Keep the cfw data directory `backups/` folder private and never commit it.

## Environment overrides

`CFW_WARP_CLI`, `CFW_DATA_DIR`, and `CFW_ENGINE_HOME` are trusted local overrides.