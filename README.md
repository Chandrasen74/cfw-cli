# cfw

Manual egress control for Cloudflare WARP + OpenCode on Windows.

[![PowerShell 5.1+](https://img.shields.io/badge/PowerShell-5.1%2B-5391FE?style=flat-square&logo=powershell&logoColor=white)](#requirements)
[![Windows](https://img.shields.io/badge/platform-Windows-0078D6?style=flat-square&logo=windows&logoColor=white)](#requirements)
[![Cloudflare WARP](https://img.shields.io/badge/Cloudflare%20WARP-proxy%20mode-F38020?style=flat-square&logo=cloudflare&logoColor=white)](#requirements)
[![License: MIT](https://img.shields.io/badge/license-MIT-green?style=flat-square)](LICENSE)

## Demo

![cfw CLI demo](assets/demo.svg)

*Illustrative terminal output with fictional example values.*

## Contents

| Section | What it covers |
| --- | --- |
| [Demo](#demo) | Illustrative terminal output |
| [What this project does](#what-this-project-does) | Scope of `cfw` and what it deliberately does not do |
| [Features](#features) | Capabilities at a glance |
| [Requirements](#requirements) | WARP, PowerShell, `curl.exe`, and optional Python |
| [Install](#install) | Cloning and running `cfw-install.ps1` |
| [Quick start](#quick-start) | First commands and the five main commands |
| [Commands](#commands) | Command reference, options, and exit codes |
| [Example `cfw status` output](#example-cfw-status-output) | Sample status box |
| [After enable: apply the proxy to your engine](#after-enable-apply-the-proxy-to-your-engine) | PowerShell and bash export and unset snippets |
| [Rotate and clear-identity details](#rotate-and-clear-identity-details) | Rotation attempts, refusal rules, and free identity purge |
| [State files and overrides](#state-files-and-overrides) | Prefs, backups, engine files, and environment variables |
| [How it works](#how-it-works) | Command flow and the egress probe |
| [Troubleshooting](#troubleshooting) | Common failures and fixes |
| [Privacy and notes](#privacy-and-notes) | Network calls, file changes, and backups |
| [Repository structure](#repository-structure) | Files in this repository and generated shims |
| [License](#license) | MIT license |

## What this project does

`cfw` is a small Windows CLI that wraps `warp-cli` (Cloudflare WARP) in SOCKS5 proxy mode on `127.0.0.1:40000` for manual egress control, and purges the local OpenCode free identity data when asked.

- **Manual only.** Commands run when you run them. There is no watcher, no scheduled task, no auto-rotate, and no shell profile hook.
- **Requires Cloudflare WARP.** `cfw` requires WARP to already be installed. It does not install WARP. It only drives `warp-cli` (`status`, `registration show`, `registration new`, `registration delete`, `mode proxy`, `proxy port`, `connect`, `disconnect`, `--version`).
- **Installable CLI.** `cfw-install.ps1` writes `cfw.cmd` and `cfw` shims into `%USERPROFILE%\.local\bin` so `cfw` works from cmd, PowerShell, and bash / Git Bash.

## Features

- Installable CLI with `%USERPROFILE%\.local\bin` shims for cmd / PowerShell and bash / Git Bash
- Colored, boxed output with spinners during waits in interactive terminals (plain polling when output is redirected)
- `status` table: WARP engine, egress proxy and IP, local state, and a suggested next command
- `enable` / `disable` lifecycle: WARP registration, proxy mode, proxy port, connection checks, saved prefs, and PowerShell / bash export and unset snippets
- `rotate`: refuses managed registrations, runs up to 3 rotation attempts with backoff, and verifies the egress IP changed
- Free identity purge for `auth.json` and `opencode.db` (via Python `sqlite3`) with timestamped backups
- Environment overrides for the WARP binary, data folder, and engine home
- Idempotent installer: safe to re-run after moving the folder
- No dependencies beyond Windows PowerShell, WARP, `curl.exe`, and optional Python

## Requirements

| Requirement | Needed for | Details |
| --- | --- | --- |
| Windows | All commands | Windows PowerShell 5.1 or PowerShell 7+. Both scripts are saved as UTF-8 with BOM and CRLF so Windows PowerShell 5.1 reads the box and status glyphs correctly. |
| Cloudflare WARP (`warp-cli`) | `status`, `enable`, `rotate` | Must already be installed. `cfw` does not install WARP. Detection order: `%ProgramFiles%\Cloudflare\Cloudflare WARP\warp-cli.exe`, `%ProgramFiles(x86)%\Cloudflare\Cloudflare WARP\warp-cli.exe`, `%LOCALAPPDATA%\Cloudflare\Cloudflare WARP\warp-cli.exe`, then `warp-cli.exe` / `warp-cli` on `PATH`, then `where.exe warp-cli`. If none is found, `cfw` prints a box with `winget install --id Cloudflare.Warp -e` and `https://1.1.1.1/` hints, then exits 1. |
| `curl.exe` | Egress IP probe | Bundled with Windows 10+. Resolved from `PATH`, then `%SystemRoot%\System32\curl.exe`. Probes `https://cloudflare.com/cdn-cgi/trace` through the local WARP proxy. |
| Python (optional) | `opencode.db` purge in `rotate` and `clear-identity` | Only needed when `opencode.db` exists. Found as `python.exe`, `python3.exe`, or `py.exe` on `PATH` (Windows Store `WindowsApps` aliases are skipped), then scanned from `%LOCALAPPDATA%\Programs\Python\Python*`, `%ProgramFiles%\Python*`, and `C:\Python*` (highest version wins). Uses only the standard library (`sqlite3`, `json`, `os`, `sys`, `time`). |

## Install

Clone the repository:

```powershell
git clone https://github.com/Chandrasen74/cfw-cli.git
cd cfw-cli
```

Run the installer from PowerShell:

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\cfw-install.ps1
```

**What the installer does**

- Creates `%USERPROFILE%\.local\bin` if it does not exist.
- Adds `%USERPROFILE%\.local\bin` to the user `PATH` if it is not already listed, and adds it to the current session `PATH`.
- Writes `cfw.cmd` (cmd / PowerShell shim), ASCII with CRLF.
- Writes `cfw` (bash / Git Bash shim), UTF-8 without BOM, LF.
- Runs a self-check (`cfw.cmd --help`) and reports whether it exited 0.
- Exits 0 on success. Exits 1 if `cfw.ps1` is missing next to `cfw-install.ps1` or a shim cannot be written.

The shims it writes look like this (`<repo>` is the absolute path to the folder containing `cfw.ps1`):

`cfw.cmd`:

```bat
@echo off
powershell -NoProfile -ExecutionPolicy Bypass -File "<repo>\cfw.ps1" %*
exit /b %ERRORLEVEL%
```

`cfw`:

```bash
#!/usr/bin/env bash
# cfw shim for bash / Git Bash. Generated by cfw-install.ps1.
exec powershell.exe -NoProfile -ExecutionPolicy Bypass -File "<repo>/cfw.ps1" "$@"
```

In the generated `cfw` shim, `<repo>` has forward slashes instead of backslashes.

The installer is idempotent. If you move the repository folder, re-run `cfw-install.ps1`: it regenerates both shims with the new absolute path and leaves the existing `PATH` entry alone. Open a new terminal afterwards so the updated `PATH` is picked up.

You can skip the installer and run the script directly:

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\cfw.ps1 status
```

## Quick start

Install once, open a new terminal, then run:

```powershell
cfw --help
cfw status
```

The five main commands:

```powershell
cfw status
cfw enable
cfw disable
cfw rotate
cfw clear-identity
```

## Commands

Usage:

```text
cfw <command> [options]
cfw --help
```

| Command | What it does |
| --- | --- |
| `status` | Read-only. Resolves `warp-cli`, reads `warp-cli --version` and `warp-cli status`, checks the proxy listener on `127.0.0.1:<port>` (prefs port, default `40000`), probes the egress IP when the listener is up, and shows prefs, engine DB, engine home, backup count, and a suggested next command. |
| `enable` | Ensures a WARP registration exists, switches WARP to proxy mode, sets the proxy port to `40000`, connects, waits up to 30 s for `Connected` and up to 8 s for the local listener, probes the egress IP, saves prefs (`enabled: true`, `port: 40000`), and prints PowerShell export lines. Does not restart the engine. |
| `disable` | Marks egress disabled in prefs (`enabled: false`) and prints PowerShell and bash unset lines. WARP itself is not disconnected. |
| `rotate` | Refuses managed registrations. Otherwise runs up to 3 rotation attempts (disconnect, registration delete, registration new, reconnect in proxy mode, verify new egress IP), then purges the free OpenCode identity, and prints a result box. |
| `clear-identity` | Purges the free OpenCode identity only (`auth.json` entry and `opencode.db` rows) with backups. |
| `help` | Shows help and exits 0. |

**Options**

| Option | Behavior |
| --- | --- |
| `-h`, `--help` (also `-help`, `/?`, `help`) | Show help and exit 0. Checked before commands and before the `--auto` note. |
| `--auto` (also `-auto`, `-a`) | Accepted for compatibility only. Prints a note that auto-rotate is manual and says to run `cfw rotate` yourself. It does not enable any background rotation. With no command, prints the note and then help, exit 0. Combined with a help flag, prints help only, exit 0. With a command, prints the note and runs the command. |

**Exit codes**

| Code | Meaning |
| --- | --- |
| `0` | Success, including help, `status` when WARP is installed, `clear-identity` with nothing left to purge, and `rotate` when both rotation and purge succeeded. |
| `1` | Failure: `warp-cli` not found, failed `enable` or prefs save, managed registration refused, rotation failure, incomplete identity purge (including Python missing while `opencode.db` exists), unknown command, or unknown argument. |

## Example `cfw status` output

Colors are omitted here; in an interactive terminal the border, glyphs, and values are colored. Values are illustrative and the box width adapts to the console.

```text
  cfw  ›  status
  Current WARP, egress, and local state

╭─ cfw · status ───────────────────────────────────────────────────────╮
│                                                                      │
│   WARP ENGINE                                                        │
│   warp-cli    %ProgramFiles%\Cloudflare\Cloudflare WARP\warp-cli.exe │
│   version     2026.9.4083.0                                          │
│   state       ● Connected                                            │
│   network     healthy                                                │
│                                                                      │
│   EGRESS                                                             │
│   proxy       socks5h://127.0.0.1:40000                              │
│   listener    ● listening on 127.0.0.1:40000                         │
│   egress IP   203.0.113.10                                           │
│   warp        on                                                     │
│                                                                      │
│   LOCAL STATE                                                        │
│   prefs       enabled · port 40000                                   │
│   prefs file  %APPDATA%\cfw-code\egress.json                         │
│   engine DB   opencode.db · 1.18 GB                                  │
│   engine home ~\.local\share\opencode                                │
│   backups     0 files · %APPDATA%\cfw-code\backups                   │
│                                                                      │
│   next        cfw rotate  switch to a fresh egress identity          │
│                                                                      │
╰──────────────────────────────────────────────────────────────────────╯
```

## After enable: apply the proxy to your engine

`enable` saves prefs and prints these exports. It does not modify environment variables and does not restart the engine. Apply them in the shell that runs the engine, then restart the engine manually so it picks up the proxy.

PowerShell:

```powershell
$env:HTTP_PROXY  = "socks5h://127.0.0.1:40000"
$env:HTTPS_PROXY = "socks5h://127.0.0.1:40000"
$env:ALL_PROXY   = "socks5h://127.0.0.1:40000"
```

bash:

```bash
export HTTP_PROXY="socks5h://127.0.0.1:40000"
export HTTPS_PROXY="socks5h://127.0.0.1:40000"
export ALL_PROXY="socks5h://127.0.0.1:40000"
```

To unset in PowerShell:

```powershell
Remove-Item Env:HTTP_PROXY, Env:HTTPS_PROXY, Env:ALL_PROXY -ErrorAction SilentlyContinue
```

To unset in bash:

```bash
unset HTTP_PROXY HTTPS_PROXY ALL_PROXY http_proxy https_proxy all_proxy
```

`cfw disable` prints these unset snippets, but it does not disconnect WARP. To stop WARP itself, run `warp-cli disconnect`.

## Rotate and clear-identity details

**Managed registrations are never rotated.** `rotate` runs `warp-cli registration show` first. If the output mentions `managed`, `mdm`, or `organization`, it prints a red `rotation refused` box and exits 1.

**Rotation flow**

1. If the proxy listener is up on `127.0.0.1:40000`, `rotate` probes the current egress IP first. If not, it notes that the current egress IP is unavailable.
2. Up to 3 attempts. Each attempt runs `warp-cli disconnect`, `warp-cli registration delete`, `warp-cli registration new`, reconnects in proxy mode on port `40000` (registration check, `mode proxy`, `proxy port 40000`, `connect`, wait for `Connected`), waits up to 8 s for the local listener, then probes the egress IP.
3. An attempt succeeds only when the new egress IP differs from the IP before rotation. If no IP was available before (proxy was not connected), a successful new probe counts.
4. Failed attempts back off 2 s after attempt 1 and 4 s after attempt 2, then retry.
5. The free identity purge always runs after the attempts, even when rotation failed.
6. `rotate` exits 1 unless both rotation and the purge succeeded. Result boxes: `rotation complete` (exit 0), `rotated, purge incomplete` (exit 1), or `rotation failed` (exit 1).

**Free identity purge**

`rotate` and `clear-identity` both run the purge. `clear-identity` runs nothing else and does not require WARP.

- `auth.json` (`%USERPROFILE%\.local\share\opencode\auth.json`): if it exists and contains an `opencode` entry, the file is copied to `%APPDATA%\cfw-code\backups\auth.json.<yyyyMMddHHmmss>.bak`, the `opencode` entry is removed, and the file is rewritten. Statuses: `removed`, `no-entry`, `absent`, `failed`.
- `opencode.db` (`%USERPROFILE%\.local\share\opencode\opencode.db`): if it exists, a temporary Python script using the standard library `sqlite3`:
  - selects rows from `credential` where `integration_id = 'opencode'`, from `account` where `url LIKE '%opencode.ai%'`, and from `control_account` where `url LIKE '%opencode.ai%'`;
  - if any rows are found, writes `free-identity-<unix>.json` to `%APPDATA%\cfw-code\backups\`, deletes those rows, sets `account_state.active_account_id = NULL` and `account_state.active_org_id = NULL`, commits, and runs `PRAGMA wal_checkpoint(TRUNCATE)`;
  - prints a JSON summary (`credentials`, `accounts`, `control_accounts`, `backed_up`, `backup`) that `cfw` parses. Statuses: `purged`, `no-rows`, `absent`, `no-python`, `failed`.
- Missing files are skipped with an info step, not an error.
- If Python is missing while `opencode.db` exists, the DB purge is skipped with a warning. `auth.json` is still purged, but the command exits 1 because the purge is incomplete.
- `clear-identity` exits 0 only for the success states (`auth.json` in `absent`, `removed`, `no-entry`; `opencode.db` in `absent`, `purged`, `no-rows`) and exits 1 otherwise, including Python missing while `opencode.db` exists.

## State files and overrides

| Path | Contents |
| --- | --- |
| `%APPDATA%\cfw-code\egress.json` | Prefs JSON written by `enable` and `disable`, for example `{ "enabled": true, "port": 40000 }`. Defaults are `enabled: false` and `port: 40000`. Unknown extra keys already in the file are preserved. |
| `%APPDATA%\cfw-code\backups\` | Timestamped backups: `auth.json.<yyyyMMddHHmmss>.bak` and `free-identity-<unix>.json`. |
| `%USERPROFILE%\.local\share\opencode\auth.json` | OpenCode auth file. The `opencode` entry is removed during the free identity purge. |
| `%USERPROFILE%\.local\share\opencode\opencode.db` | OpenCode SQLite database. Free identity rows are removed during the purge. |

> **Warning:** backups in `%APPDATA%\cfw-code\backups\` contain credential material (tokens) in plain JSON, and `auth.json` itself holds credentials. Keep these files private, do not share them, and never commit them to a repository.

**Environment overrides**

| Variable | Default | Effect |
| --- | --- | --- |
| `CFW_WARP_CLI` | auto-detected | Explicit path to `warp-cli.exe`, or a command name. When set, auto-detection is skipped; if it cannot be resolved, `cfw` treats WARP as missing. |
| `CFW_DATA_DIR` | `%APPDATA%\cfw-code` | Alternate folder for `egress.json` and `backups\`. |
| `CFW_ENGINE_HOME` | `%USERPROFILE%\.local\share\opencode` | Alternate engine home containing `auth.json` and `opencode.db`. |

## How it works

1. **Resolve `warp-cli`:** `CFW_WARP_CLI` if set, otherwise the three WARP install folders, `warp-cli.exe` / `warp-cli` on `PATH`, then `where.exe warp-cli`.
2. **Read state:** run `warp-cli --version` and `warp-cli status`. The state word is mapped to `Connected`, `Disconnected`, `Connecting`, `Disconnecting`, `Not registered`, or `Unknown`. `status` checks whether `127.0.0.1:<port>` accepts TCP connections.
3. **Proxy setup (`enable` and `rotate`):** check registration with `warp-cli registration show`, create one with `warp-cli registration new` when missing, run `warp-cli mode proxy`, `warp-cli proxy port 40000`, and `warp-cli connect`, then wait for WARP to report `Connected` and for the local listener to accept connections.
4. **Egress probe:** run `curl.exe -s --max-time 8 --connect-timeout 3 --socks5-hostname 127.0.0.1:<port> https://cloudflare.com/cdn-cgi/trace` and parse `ip=` and `warp=` from the response.
5. **Rotation:** loop `disconnect`, `registration delete`, `registration new`, proxy setup, and probe until the IP changes or 3 attempts are used.
6. **Identity purge:** `auth.json` is backed up and edited in place; `opencode.db` is backed up and cleaned by a temporary Python script using the standard library `sqlite3`. The temporary script is deleted afterwards.

## Troubleshooting

| Symptom | Likely cause | Fix |
| --- | --- | --- |
| `Cloudflare WARP not found` box, exit 1 | `warp-cli` was not found in the standard WARP folders, on `PATH`, or via `where.exe`, or `CFW_WARP_CLI` does not resolve. | Install Cloudflare WARP (`winget install --id Cloudflare.Warp -e` or `https://1.1.1.1/`), then re-run `cfw status`. If WARP lives in a custom folder, point `CFW_WARP_CLI` at `warp-cli.exe`. |
| `rotation refused` box, exit 1 | `warp-cli registration show` mentions `managed`, `mdm`, or `organization`. | `cfw rotate` only rotates personal / free registrations. Run `warp-cli registration show` to confirm, and rotate through your organization's process instead. |
| `Proxy listener is not up on 127.0.0.1:40000` warning after `enable`, or `listener ○ not listening` in `status` | WARP reported `Connected` but the local SOCKS5 listener did not open within 8 s, or another process owns the port. | Check `warp-cli status`. Re-run `cfw enable` (it re-applies `mode proxy`, `proxy port 40000`, `connect`, and waits for the listener). Make sure nothing else is bound to port `40000`. |
| Engine still connects directly | `cfw enable` only saves prefs and prints exports; it does not change environment variables or restart the engine. | Apply the `HTTP_PROXY`, `HTTPS_PROXY`, `ALL_PROXY` exports in the shell that starts the engine, then restart the engine manually. Use `cfw disable` and the unset snippets to return to a direct connection. |
| `Egress probe failed` or `curl.exe not found; egress probe skipped` | `curl.exe` is missing, or the probe through the local proxy timed out or returned no `ip=` line. | Confirm `curl.exe` is on `PATH` or at `%SystemRoot%\System32\curl.exe`. Test manually: `curl.exe -s --max-time 8 --socks5-hostname 127.0.0.1:40000 https://cloudflare.com/cdn-cgi/trace`. |
| `opencode.db: purge skipped, Python not found`, exit 1 | `opencode.db` exists but no `python.exe`, `python3.exe`, or `py.exe` was found (Windows Store `WindowsApps` aliases are ignored). | Install Python or put one of those executables on `PATH`. `cfw` also scans `%LOCALAPPDATA%\Programs\Python\Python*`, `%ProgramFiles%\Python*`, and `C:\Python*`. `auth.json` was still backed up and cleaned; re-run `cfw clear-identity` after installing Python. |
| `rotation failed` box, exit 1 | All 3 attempts failed, the probe failed, or every attempt returned the same egress IP. | Run `cfw status` and confirm WARP is `Connected` and the listener is up, then retry `cfw rotate`. The free identity purge still ran; the result box shows whether it succeeded. |
| Port 40000 busy | Another process is bound to `127.0.0.1:40000`, so WARP cannot use it or `cfw` probes the wrong listener. | Find the owner with `netstat -ano | findstr :40000`, stop that process, then re-run `cfw enable` or `cfw rotate`. `enable` and `rotate` always use port `40000`; `status` uses the port from prefs (default `40000`). |

## Privacy and notes

- `cfw` runs entirely on your Windows machine. It has no telemetry and never uploads files.
- The only network call made by `cfw` is the `curl.exe` egress probe to `https://cloudflare.com/cdn-cgi/trace` through the local WARP SOCKS5 proxy (`127.0.0.1:40000`). WARP itself connects to Cloudflare as it normally does.
- `cfw` modifies `auth.json` and `opencode.db` only during `rotate` and `clear-identity`. Whenever it changes those files, it writes a backup to `%APPDATA%\cfw-code\backups\` first.
- `cfw` does not install WARP and does not request elevation beyond whatever `warp-cli` itself requires.
- Manual only: no watcher, no scheduled task, no auto-rotate, and no shell profile hook. `enable` does not modify environment variables or restart your engine; it prints the exports to apply yourself.
- Backups contain tokens in plain JSON. Keep `%APPDATA%\cfw-code\backups\` private and never commit it; `.gitignore` ignores `*.bak` and `backups/`.

## Repository structure

```text
cfw-cli/
├── assets/
│   └── demo.svg
├── cfw.ps1
├── cfw-install.ps1
├── README.md
├── LICENSE
└── .gitignore
```

| File | Purpose |
| --- | --- |
| `cfw.ps1` | Main CLI: `status`, `enable`, `disable`, `rotate`, `clear-identity`, and help. |
| `cfw-install.ps1` | Idempotent installer for the `%USERPROFILE%\.local\bin` shims and user `PATH` entry. |
| `README.md` | This documentation. |
| `LICENSE` | MIT license text. |
| `.gitignore` | Ignores generated and runtime artifacts: `*.bak`, `*.tmp`, `*.log`, `backups/`, `__pycache__/`, `.DS_Store`, `Thumbs.db`. |
| `assets/demo.svg` | Illustrative terminal screenshot used in this README. |

The shims `%USERPROFILE%\.local\bin\cfw.cmd` and `%USERPROFILE%\.local\bin\cfw` are generated by `cfw-install.ps1`; they are not part of this repository. They contain the absolute path to `cfw.ps1`, so re-run the installer after moving the folder.

## License

MIT. See [LICENSE](LICENSE).

Copyright (c) 2026 Chandrasen74.
