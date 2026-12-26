# cfw

Manual egress control for Cloudflare WARP + Tor + OpenCode on Windows, Linux, and macOS.

[![PowerShell 5.1+](https://img.shields.io/badge/PowerShell-5.1%2B-5391FE?style=flat-square&logo=powershell&logoColor=white)](#requirements)
[![Platforms](https://img.shields.io/badge/platform-Windows%20%7C%20Linux%20%7C%20macOS-0078D6?style=flat-square)](#requirements)
[![Cloudflare WARP](https://img.shields.io/badge/Cloudflare%20WARP-proxy%20mode-F38020?style=flat-square&logo=cloudflare&logoColor=white)](#requirements)
[![Tor optional](https://img.shields.io/badge/Tor-optional%20egress-7D4698?style=flat-square)](#tor-egress)
[![License: MIT](https://img.shields.io/badge/license-MIT-green?style=flat-square)](LICENSE)

## Demo

![cfw CLI demo](assets/demo.svg)

*Illustrative terminal output with fictional example values. Shows the combined WARP + Tor `cfw status`, `cfw rotate` rotating both engines (with `Via (warp)` and `Via (tor)`), and `cfw opencode restart`.*

## Contents

| Section | What it covers |
| --- | --- |
| [Demo](#demo) | Illustrative terminal output |
| [What this project does](#what-this-project-does) | Scope of `cfw` and what it deliberately does not do |
| [Features](#features) | Capabilities at a glance |
| [Requirements](#requirements) | WARP, optional Tor, OpenCode, PowerShell 5.1+ (`pwsh` or Windows PowerShell), curl, and optional Python |
| [Install](#install) | Cloning and running `cfw-install.ps1` |
| [Quick start](#quick-start) | First commands and the main commands |
| [Commands](#commands) | Command reference, options, and exit codes |
| [Example `cfw status` output](#example-cfw-status-output) | Sample status box |
| [After enable: apply the proxy to your engine](#after-enable-apply-the-proxy-to-your-engine) | PowerShell and bash export and unset snippets |
| [Tor egress](#tor-egress) | Optional Tor status, enable, disable, rotate, and prefs |
| [Rotate and clear-identity details](#rotate-and-clear-identity-details) | Rotation attempts, refusal rules, and free identity purge |
| [Doctor](#doctor) | Local dependency and state diagnostics |
| [Version](#version) | Version and platform information |
| [Backup and restore](#backup-and-restore) | Manual engine file backups and restore confirmation |
| [Config](#config) | Configuration defaults, overrides, and initialization |
| [PowerShell completion](#powershell-completion) | Shell argument completion setup |
| [JSON status](#json-status) | Machine-readable status output |
| [State files and overrides](#state-files-and-overrides) | Prefs, backups, engine files, and environment variables |
| [How it works](#how-it-works) | Command flow and the egress probe |
| [Troubleshooting](#troubleshooting) | Common failures and fixes |
| [Privacy and notes](#privacy-and-notes) | Network calls, file changes, and backups |
| [Repository structure](#repository-structure) | Files in this repository and generated shims |
| [License](#license) | MIT license |

## What this project does

`cfw` is a cross-platform CLI that wraps `warp-cli` (Cloudflare WARP) in SOCKS5 proxy mode on `127.0.0.1:40000`, can drive an optional local Tor process on `127.0.0.1:9050` for manual egress control, and purges the local OpenCode free identity data when asked.

- **Manual only.** Commands run when you run them. There is no watcher, no scheduled task, no auto-rotate, and no shell profile hook.
- **Requires Cloudflare WARP or optional Tor.** WARP commands drive `warp-cli` (`status`, `registration show`, `registration new`, `registration delete`, `mode proxy`, `proxy port`, `connect`, `disconnect`, `--version`). Tor commands drive `tor` (`status`, `enable`, `disable`, `rotate`). If `warp-cli` or `tor` is missing, an interactive first run offers to install it after confirmation: Windows uses `winget`, macOS uses Homebrew, and Linux uses `apt-get`/`dnf`/`pacman` depending on what is available. Tor is optional: if `tor` is missing and you decline installation, cfw prints an install hint from torproject.org and exits 1 without downloading anything. When OpenCode is not found and its engine home is also missing, `rotate` and `clear-identity` offer an optional `npm install -g opencode-ai` after confirmation.
- **WARP and Tor side by side.** `status` shows both engines and their egress IPs. Prefs keep WARP (`enabled`, `port`) and Tor (`tor.enabled`, `tor.port`, `tor.socksPort`, `tor.controlPort`) together, and proxy environment variables choose which egress a shell uses.
- **Installable CLI.** `cfw-install.ps1` writes a `cfw` bash shim into `~/.local/bin` on all platforms, plus a `cfw.cmd` shim on Windows. It registers that folder on PATH for the current session and in the platform's user PATH setup.

## Features

- Installable CLI with `~/.local/bin` shims for PowerShell and bash, plus a `cfw.cmd` shim on Windows
- Colored, boxed output with spinners during waits in interactive terminals (plain polling when output is redirected)
- `status` table and JSON status output: WARP engine, Tor engine, egress proxy and IPs, local state, and a suggested next command
- Optional `tor status`, `tor enable`, `tor disable`, and `tor rotate` commands with managed `torrc`, cookie-auth control port, NEWNYM rotation, restart fallback, and attempt log
- `warp status`, `warp enable`, `warp disable`, and `warp rotate` subcommands mirroring `tor`
- `opencode start`, `opencode stop`, and `opencode restart` subcommands to stop/start the OpenCode server (so the engine picks up proxy/identity changes)
- `doctor` diagnostics for WARP, Tor, OpenCode, curl, Python, local files, data directory access, and proxy port
- Timestamped `backup` and confirmation-protected `restore` for engine auth and database files
- Configurable port, probe URL, rotation attempts, probe timeout, and Tor SOCKS/control ports
- PowerShell argument completion script through `cfw completion`, including Tor, warp, and opencode subcommands
- `enable` / `disable` lifecycle: WARP registration, proxy mode, proxy port, connection checks, saved prefs, and PowerShell / bash export and unset snippets
- `rotate`: refuses managed registrations, runs up to 3 rotation attempts with backoff, verifies the egress IP changed, and (when Tor is running) also rotates Tor, reporting both WARP and Tor results side by side
- Free identity purge for `auth.json` and `opencode.db` (via Python `sqlite3`) with timestamped backups
- Environment overrides for the WARP binary, Tor binary, Tor cookie file, data folder, and engine home
- Idempotent installer: safe to re-run after moving the folder
- No required dependencies beyond PowerShell, curl, and WARP or Tor for the relevant commands; Python 3 and npm are optional

## Requirements

| Requirement | Needed for | Details |
| --- | --- | --- |
| Windows, Linux, or macOS | All commands | PowerShell 5.1+ (`pwsh` on Windows, Linux, and macOS, or Windows PowerShell 5.1 on Windows). The scripts are kept compatible with both and saved as UTF-8 with BOM and CRLF for Windows PowerShell 5.1. |
| Cloudflare WARP (`warp-cli`) | WARP commands: `status`, `enable`, `rotate`, `doctor` | If WARP is missing and Tor is also absent, an interactive first run can install it after you confirm: Windows uses `winget install --id Cloudflare.Warp -e --accept-source-agreements --accept-package-agreements`, macOS uses `brew install --cask cloudflare-warp`, and Linux uses `sudo apt-get install -y cloudflare-warp`, `sudo dnf install -y cloudflare-warp`, or `sudo pacman -S --noconfirm cloudflare-warp`, depending on the available package manager. You can also download it from [1.1.1.1](https://1.1.1.1/). Detection checks common platform install locations, then `PATH`. When OpenCode is missing and its engine home does not exist, `rotate` and `clear-identity` also offer the optional npm install after confirmation. |
| Tor (`tor` / `tor.exe`, optional) | `tor status`, `tor enable`, `tor disable`, `tor rotate`; optional Tor probe in `status` and `doctor` | If `tor` is missing, `cfw tor` prompts to install it after confirmation: Windows uses `winget install --id TorProject.TorBrowser`, macOS uses `brew install tor`, and Linux uses `sudo apt-get install -y tor`, `sudo dnf install -y tor`, or `sudo pacman -S --noconfirm tor`. You can also download it from [torproject.org](https://www.torproject.org/download/). Detection checks `CFW_TOR`, common Tor Browser / Tor Bundle / `C:\Tor` paths on Windows, `/usr/bin/tor`, `/usr/local/bin/tor`, `/opt/homebrew/bin/tor`, `/opt/local/bin/tor`, and `/usr/sbin/tor` on Linux and macOS, then `PATH`. If you decline installation, cfw prints an install hint and exits 1 without downloading anything. `tor rotate` against an external Tor needs only its control port and cookie. Default ports are SOCKS5 `9050` and control `9051`. |
| OpenCode (`opencode`) | Diagnostics and optional install | `doctor` and `status` report whether the CLI is on `PATH`. When both the CLI and engine home are missing, interactive `rotate` and `clear-identity` can install it with `npm install -g opencode-ai` after confirmation. In non-interactive use, cfw prints the install command instead. |
| `curl` | Egress IP probe | Standard `curl` is used on Linux and macOS. On Windows, `curl.exe` is resolved from `PATH` and then `%SystemRoot%\System32\curl.exe`. It probes `https://cloudflare.com/cdn-cgi/trace` through the local WARP proxy or through Tor's SOCKS5 port. |
| Python 3 (optional) | `opencode.db` purge in `rotate` and `clear-identity` | Only needed when `opencode.db` exists. `cfw` searches for `python3`, `python`, or `py` on `PATH`, plus common platform install locations. Uses only the standard library (`sqlite3`, `json`, `os`, `sys`, `time`). |

## Install

Clone the repository:

```powershell
git clone https://github.com/Chandrasen74/cfw-cli.git
cd cfw-cli
```

PowerShell 5.1+ is required: use `pwsh` (PowerShell 7+) on Windows, Linux, or macOS, or Windows PowerShell 5.1 on Windows. Run the installer from the repository folder:

```powershell
pwsh -NoProfile -File ./cfw-install.ps1
```

### One-line install (no clone)

Download and run the installer in one step (PowerShell 5.1+):

```powershell
irm https://raw.githubusercontent.com/Chandrasen74/cfw-cli/main/cfw-install.ps1 -OutFile $env:TEMP\cfw-install.ps1; irm https://raw.githubusercontent.com/Chandrasen74/cfw-cli/main/cfw.ps1 -OutFile $env:TEMP\cfw.ps1; & $env:TEMP\cfw-install.ps1
```

**What the installer does**

- Creates `~/.local/bin` if it does not exist.
- On Windows, adds `~/.local/bin` to the user `PATH` and current session, and writes `cfw.cmd` for cmd and PowerShell.
- On Linux and macOS, idempotently adds a marked PATH block to `~/.profile` and to existing `~/.bashrc` and `~/.zshrc` files, and updates the current session PATH.
- Writes the `cfw` bash shim on every platform and marks it executable with `chmod +x` on Linux and macOS.
- Runs a self-check using `cfw.cmd --help` on Windows or the bash shim directly on Linux and macOS.
- Exits 0 on success. Exits 1 if `cfw.ps1` is missing next to `cfw-install.ps1` or a shim cannot be written.

On Linux and macOS, open a new shell or run `source ~/.profile` after installation to load the PATH change. The installer handles the shim's executable permission.

The installer is idempotent. If you move the repository folder, re-run `cfw-install.ps1` to regenerate the shims with the new absolute path. Existing PATH setup is left in place. You can also run the script directly:

```powershell
pwsh -NoProfile -File ./cfw.ps1 status
```

If `warp-cli` or `tor` is missing on the first run, `cfw` offers to install it after confirmation. The default answer is No. Confirm only if you want to run the listed platform installer. `rotate` and `clear-identity` can also offer to install OpenCode with npm when both the CLI and engine home are missing.

## Quick start

Install once, open a new terminal, then run:

```powershell
cfw --help
cfw status
```

The main commands:

```powershell
cfw status
cfw enable
cfw disable
cfw rotate
cfw clear-identity
cfw doctor
cfw version
cfw backup
cfw config
```

Tor subcommands:

```powershell
cfw tor status
cfw tor enable
cfw tor disable
cfw tor rotate
```

Warp subcommands:

```powershell
cfw warp status
cfw warp enable
cfw warp disable
cfw warp rotate
```

OpenCode subcommands:

```powershell
cfw opencode start
cfw opencode stop
cfw opencode restart
```

## Commands

Usage:

```text
cfw <command> [options]
cfw --help
```

| Command | What it does |
| --- | --- |
| `status` | Read-only. Resolves `warp-cli` and `tor`, reads `warp-cli --version`/`status` and `tor --version`, checks the WARP proxy listener on `127.0.0.1:<port>` (prefs port, default `40000`) and the Tor SOCKS5 and control listeners (default `9050`/`9051`), probes each available egress IP, and shows prefs, engine DB, engine home, backup count, and a suggested next command. If neither WARP nor Tor is present, offers the WARP install prompt. |
| `enable` | Ensures a WARP registration exists, switches WARP to proxy mode, sets the proxy port to `40000`, connects, waits up to 30 s for `Connected` and up to 8 s for the local listener, probes the egress IP, saves prefs (`enabled: true`, `port: 40000`), and prints PowerShell export lines. Does not restart the engine. |
| `disable` | Marks WARP egress disabled in prefs (`enabled: false`) and prints PowerShell and bash unset lines. WARP itself is not disconnected and the saved `tor` prefs are preserved. |
| `rotate` | Refuses managed registrations. Otherwise runs up to 3 rotation attempts (disconnect, registration delete, registration new, reconnect in proxy mode, verify new egress IP), then purges the free OpenCode identity, and prints a result box. If Tor is installed and listening, `rotate` also requests a new Tor circuit (NEWNYM, or managed Tor restart fallback) and reports both WARP and Tor results side by side. |
| `warp status` | Read-only WARP view. Resolves `warp-cli`, reads `warp-cli --version`/`status`, checks the WARP proxy listener on `127.0.0.1:<port>` (prefs port, default `40000`), probes the egress IP, and shows prefs plus a suggested next command. `cfw status` shows both WARP and Tor side by side. |
| `warp enable` | Ensures a WARP registration exists, switches WARP to proxy mode, sets the proxy port to `40000`, connects, waits up to 30 s for `Connected` and up to 8 s for the local listener, probes the egress IP, saves prefs (`enabled: true`, `port: 40000`), and prints PowerShell export lines. Does not restart the engine. |
| `warp disable` | Marks WARP egress disabled in prefs (`enabled: false`) and prints PowerShell and bash unset lines. WARP itself is not disconnected and the saved `tor` prefs are preserved. |
| `warp rotate` | Refuses managed registrations. Otherwise runs up to 3 rotation attempts (disconnect, registration delete, registration new, reconnect in proxy mode, verify new egress IP), then purges the free OpenCode identity, and prints a result box. |
| `tor status` | Read-only. Shows the Tor binary, version from `tor --version`, on/off state (on only when the SOCKS5 listener is up; a control-only listener is not counted as running), configured ports, prefs, managed pid, and Tor egress IP probed through Tor SOCKS5. Missing Tor prints an install hint and exits 1. |
| `tor enable` | Starts `tor -f <data dir>\tor\torrc` when Tor is not already listening (managed instance with SOCKS5, cookie-auth control port, and its own data/log files under the cfw data directory), waits for the SOCKS5 listener, verifies egress through Tor, saves `tor.enabled: true`, `tor.port`, `tor.socksPort`, `tor.controlPort`, `tor.managed`, and `tor.pid`, and prints `socks5h://127.0.0.1:9050` exports. An existing listener on the SOCKS port is reused only after a SOCKS5 probe and control-port authentication (or a matching running cfw-managed pid) confirm it is Tor; an unverified listener is rejected with exit 1 and prefs are not enabled. A cfw-managed Tor on different ports is stopped before starting on the new ports. |
| `tor disable` | Stops the Tor process only when `cfw` started it (`managed` and recorded pid). Leaves an external Tor process running with a warning. Saves `tor.enabled: false` and prints PowerShell and bash unset snippets. |
| `tor rotate` | Sends `SIGNAL NEWNYM` on the Tor control port using cookie authentication; restarts the cfw-managed Tor process as a fallback when control authentication is unavailable; waits for a new circuit, probes the egress IP, retries up to `maxAttempts` (default 3) with backoff, and exits 1 unless the Tor egress IP changed. Logs attempts to `tor-rotate.log`. |
| `opencode start` | Starts the OpenCode server process. |
| `opencode stop` | Stops the running OpenCode server process (`opencode.exe` / `opencode`). |
| `opencode restart` | Stops and restarts the OpenCode server. |
| `clear-identity` | Purges the free OpenCode identity only (`auth.json` entry and `opencode.db` rows) with backups. |
| `doctor` | Checks PowerShell/platform, WARP, Tor (optional), curl, Python, data directory write access, prefs JSON, engine DB readability, proxy port, and backups. Exits 1 only when WARP or curl is missing. |
| `version` | Prints the cfw version, platform, and PowerShell version. `--version`, `-version`, and `-v` are aliases. |
| `backup` | Copies existing `auth.json` and `opencode.db` into a timestamped folder under `backups/`, with a `manifest.json`. Does not modify the source files. |
| `restore <backup-folder>` | Restores backed-up `auth.json` and/or `opencode.db` from a folder under `backups/` or a full folder path. Prompts before overwriting; use `--yes` to skip the prompt. |
| `config` | Prints the effective configuration. `config --init` writes default values, and `config set <key> <value>` updates a value. |
| `completion` | Prints PowerShell `Register-ArgumentCompleter` code for the current shell. |
| `help` | Shows help and exits 0. |

**Options**

| Option | Behavior |
| --- | --- |
| `-h`, `--help` (also `-help`, `/?`, `help`) | Show help and exit 0. Checked before commands and before the `--auto` note. |
| `--version`, `-version`, `-v` | Print version, platform, and PowerShell information, then exit 0. |
| `status --json` | Print one compact JSON object to stdout without the normal status box. |
| `restore <folder> --yes` | Restore without an interactive confirmation prompt. |
| `--port`, `--probe-url`, `--max-attempts`, `--timeout-seconds` | Override the matching configuration value for this invocation. Each option accepts a following value or `--name=value`. |
| `--auto` (also `-auto`, `-a`) | Accepted for compatibility only. Prints a note that auto-rotate is manual and says to run `cfw rotate` yourself. It does not enable any background rotation. With no command, prints the note and then help, exit 0. Combined with a help flag, prints help only, exit 0. With a command, prints the note and runs the command. |

**Exit codes**

| Code | Meaning |
| --- | --- |
| `0` | Success, including help, `status` when WARP or Tor is installed, `clear-identity` with nothing left to purge, and `rotate` when both rotation and purge succeeded. |
| `1` | Failure: `warp-cli` not found for WARP commands, `tor` not found for Tor commands, failed `enable`, `tor enable`, `warp enable`, or prefs save, managed registration refused, rotation failure, incomplete identity purge (including Python missing while `opencode.db` exists), unknown command or Tor/warp subcommand, or unknown argument. |

## Example `cfw status` output

Colors are omitted here; in an interactive terminal the border, glyphs, and values are colored. Values are illustrative and the box width adapts to the console.

```text
  cfw  ›  status
  Current WARP, Tor, egress, and local state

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
│   TOR                                                                │
│   tor         ○ off                                                  │
│   binary      tor not found                                          │
│   hint        Install Tor from https://www.torproject.org/download/  │
│                                                                      │
│   LOCAL STATE                                                        │
│   prefs       enabled · port 40000                                   │
│   prefs file  %APPDATA%\cfw-code\egress.json                         │
│   engine DB   opencode.db · 1.18 GB                                  │
│   engine home ~\.local\share\opencode                                │
│   OpenCode    %LOCALAPPDATA%\Programs\opencode\opencode.exe          │
│   backups     0 files · %APPDATA%\cfw-code\backups                   │
│                                                                      │
│   next        cfw rotate  switch to a fresh egress identity          │
│                                                                      │
╰──────────────────────────────────────────────────────────────────────╯
```

## After enable: apply the proxy to your engine

`enable` saves prefs and prints these exports. It does not modify environment variables and does not restart the engine. Apply them in the shell that runs the engine, then restart the engine so it picks up the proxy. To restart the engine (and have cfw stop and start the OpenCode server for you), use `cfw opencode restart`. After `cfw rotate`, run `cfw opencode restart` so the engine picks up the new WARP/Tor egress.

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

## Tor egress

Tor support is optional and manual, alongside WARP. `cfw` does not download or install Tor. Install Tor from [torproject.org](https://www.torproject.org/download/) or your package manager. If `tor` is missing, Tor commands print an install hint and exit 1. On Windows, `CFW_TOR` can point to `tor.exe`; otherwise detection checks common Tor Browser and Tor Bundle paths under `%ProgramFiles%`, `%ProgramFiles(x86)%`, `%LOCALAPPDATA%`, and `%USERPROFILE%`, then `C:\Tor\tor.exe`, then `tor.exe` on `PATH`. On Linux and macOS it checks `CFW_TOR`, `/usr/bin/tor`, `/usr/local/bin/tor`, `/opt/homebrew/bin/tor`, `/opt/local/bin/tor`, and `/usr/sbin/tor`, then `tor` on `PATH`.

```powershell
cfw tor status
cfw tor enable
cfw tor disable
cfw tor rotate
```

| Command | Behavior |
| --- | --- |
| `tor status` | Shows the Tor binary, `tor --version` output, running state (on only when the SOCKS5 listener is up), configured ports, prefs, managed pid, and the Tor egress IP from a probe through Tor SOCKS5. |
| `tor enable` | If Tor is not already listening on SOCKS5, starts a cfw-managed `tor -f <data dir>\tor\torrc` with SOCKS5 on `127.0.0.1:9050`, control on `127.0.0.1:9051`, cookie authentication, and its own data and log files under the cfw data directory. Waits up to 45 s for the SOCKS listener, probes the egress IP through Tor up to 4 times (4 s apart), saves `tor.enabled: true` plus the ports and managed pid to `egress.json`, and prints PowerShell and bash exports for `socks5h://127.0.0.1:9050`. If something is already listening on the SOCKS port, cfw probes it through SOCKS5 and confirms it is Tor through control-port authentication or a running cfw-managed pid; an unverified listener is rejected with exit 1 and prefs are not enabled. If a cfw-managed Tor is running on different ports, it is stopped first. On failure, prefs are not enabled and a Tor process started by cfw is stopped. |
| `tor disable` | Stops Tor only when it is the cfw-managed process (tracked by `managed` and `pid`). An external Tor process is left running with a warning. Saves `tor.enabled: false`, clears the managed record when stopped, and prints PowerShell and bash unset snippets. |
| `tor rotate` | Requires the Tor SOCKS5 listener and a working current Tor probe, then sends `SIGNAL NEWNYM` on the control port using cookie authentication (`CFW_TOR_COOKIE_FILE`, the managed `control_auth_cookie`, or common system cookie paths; every existing cookie file is tried). If control authentication fails and Tor is cfw-managed, it restarts the managed Tor process as a fallback (the Tor binary is only required for this managed restart, not for external Tor control-port rotation) and marks Tor disabled in prefs if the restart fails. It waits 3 s, probes the new egress IP, retries up to `maxAttempts` (default 3, clamped to 1-3) with 8 s backoff, and succeeds only when the IP differs from the starting IP. Attempts are logged to `tor-rotate.log`. An external Tor process without a usable control port cannot be restarted by cfw. |

Tor ports are configurable with `cfw config set torSocksPort <port>` and `cfw config set torControlPort <port>`, or with `CFW_TOR_SOCKS_PORT` and `CFW_TOR_CONTROL_PORT`. Defaults are `9050` and `9051`; the two Tor ports must differ and must not collide with the WARP proxy port (`40000` by default). `cfw config set` rejects collisions, startup validation resets colliding saved values to defaults so saved prefs apply again, and `Get-TorPorts` rejects any remaining collision with a clear error. Saved prefs record the last used ports in `tor.socksPort`, `tor.port`, and `tor.controlPort`.

After `tor enable`, apply the exports in the shell that starts your engine and restart the engine manually, exactly as with WARP. `cfw` does not change environment variables. WARP and Tor can both be enabled in prefs and run at the same time; the `HTTP_PROXY`, `HTTPS_PROXY`, and `ALL_PROXY` values you export choose the egress for that shell.

```powershell
$env:HTTP_PROXY  = "socks5h://127.0.0.1:9050"
$env:HTTPS_PROXY = "socks5h://127.0.0.1:9050"
$env:ALL_PROXY   = "socks5h://127.0.0.1:9050"
```

```bash
export HTTP_PROXY="socks5h://127.0.0.1:9050"
export HTTPS_PROXY="socks5h://127.0.0.1:9050"
export ALL_PROXY="socks5h://127.0.0.1:9050"
```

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

- `auth.json` (under the engine home): if it exists and contains an `opencode` entry, it is backed up under the cfw data directory, the entry is removed, and the file is rewritten. Statuses: `removed`, `no-entry`, `absent`, `failed`.
- `opencode.db` (under the engine home): if it exists, a temporary Python script using the standard library `sqlite3`:
  - selects rows from `credential` where `integration_id = 'opencode'`, from `account` where `url LIKE '%opencode.ai%'`, and from `control_account` where `url LIKE '%opencode.ai%'`;
  - if any rows are found, writes `free-identity-<unix>.json` to the cfw data directory's `backups` folder, deletes those rows, sets `account_state.active_account_id = NULL` and `account_state.active_org_id = NULL`, commits, and runs `PRAGMA wal_checkpoint(TRUNCATE)`;
  - prints a JSON summary (`credentials`, `accounts`, `control_accounts`, `backed_up`, `backup`) that `cfw` parses. Statuses: `purged`, `no-rows`, `absent`, `no-python`, `failed`.
- Missing files are skipped with an info step, not an error.
- If Python is missing while `opencode.db` exists, the DB purge is skipped with a warning. `auth.json` is still purged, but the command exits 1 because the purge is incomplete.
- `clear-identity` exits 0 only for the success states (`auth.json` in `absent`, `removed`, `no-entry`; `opencode.db` in `absent`, `purged`, `no-rows`) and exits 1 otherwise, including Python missing while `opencode.db` exists.

## Doctor

`cfw doctor` runs local checks and prints an `ok`, warning, or failure for each item. WARP and curl are critical checks, so the command exits 1 if either is missing. Tor is optional: missing Tor is reported as an info note, while an installed Tor binary and its SOCKS5 listener are reported when present. OpenCode, Python, prefs, the database, data directory access, the configured proxy port, and the backups folder are reported as optional or non-critical checks. The doctor command does not connect or disconnect WARP, start or stop Tor, edit prefs, or change engine files.

## Version

`cfw version` prints the version from the repository's `VERSION` file, plus the current platform and PowerShell version. If the `VERSION` file is absent or empty, the command reports `1.7.1` (the built-in fallback). Use `cfw --version`, `cfw -version`, or `cfw -v` for the same output.

## Backup and restore

`cfw backup` creates a timestamped subfolder in the cfw data directory's `backups/` folder. Existing `auth.json` and `opencode.db` files are copied without modifying their sources. Each folder includes a `manifest.json` with the timestamp, backed-up names, byte sizes, and source paths. If the engine home does not exist, the command exits 1.

Restore a backup by its folder name or full path:

```powershell
cfw restore backup-20261225-120000-000
cfw restore backup-20261225-120000-000 --yes
```

Without `--yes`, cfw asks before copying files into the engine home. Restore can overwrite matching destination files, so inspect the folder before confirming. The manifest is required, and only `auth.json` and `opencode.db` are restored.

## Config

The optional `config.json` file lives in the cfw data directory. Its default values are:

```json
{
  "port": 40000,
  "probeUrl": "https://cloudflare.com/cdn-cgi/trace",
  "maxAttempts": 3,
  "timeoutSeconds": 8,
  "torSocksPort": 9050,
  "torControlPort": 9051
}
```

Configuration precedence is command-line flags, environment variables, `config.json`, then built-in defaults. Supported environment variables are `CFW_PORT`, `CFW_PROBE_URL`, `CFW_MAX_ATTEMPTS`, `CFW_TIMEOUT_SECONDS`, `CFW_TOR_SOCKS_PORT`, and `CFW_TOR_CONTROL_PORT`. Command-line overrides are `--port`, `--probe-url`, `--max-attempts`, and `--timeout-seconds`. `CFW_TOR` and `CFW_TOR_COOKIE_FILE` are separate path overrides described under [State files and overrides](#state-files-and-overrides).

```powershell
cfw config
cfw config --init
cfw config set port 40001
cfw config set torSocksPort 19050
cfw config set torControlPort 19051
cfw status --port 40001
```

`config set` writes the selected value to `config.json`. `config --init` writes a file containing the defaults. `torSocksPort` and `torControlPort` must differ.

## PowerShell completion

Print the argument completer and register it in the current PowerShell session:

```powershell
$completion = cfw completion
Invoke-Expression ($completion -join "`n")
```

The completer suggests cfw commands, common flags, and the `tor` subcommands (`status`, `enable`, `disable`, `rotate`). Setting `CFW_COMPLETION=0` disables automatic completer registration when the script is loaded.

## JSON status

`cfw status --json` emits one compact JSON object to stdout and exits 0, without the boxed status view or WARP install prompt. The object includes `warpCli`, `warpVersion`, `warpState`, `network`, `proxy`, `listener`, `egressIp`, `warpOn`, `prefsEnabled`, `prefsPort`, `prefsFile`, `engineDb`, `engineDbSizeBytes`, `engineHome`, `backupsCount`, `backupsDir`, `torInstalled`, `torRunning`, `torEgressIp`, `torSocksPort`, `torControlPort`, `torEnabled`, `tor`, and `next`. The nested `tor` object includes `installed`, `binary`, `version`, `running`, `socksListening`, `controlListening`, `socksPort`, `controlPort`, `egressIp`, `exitWarp`, `enabled`, `managed`, and `pid`. When a value is unavailable, it is empty or null as appropriate.

## State files and overrides

| Path | Contents |
| --- | --- |
| Windows: `%APPDATA%\cfw-code\egress.json`; Linux/macOS: `${XDG_CONFIG_HOME:-~/.config}/cfw-code/egress.json` | Prefs JSON written by `enable`, `disable`, `tor enable`, and `tor disable`, for example `{ "enabled": true, "port": 40000, "tor": { "enabled": false, "port": 9050, "socksPort": 9050, "controlPort": 9051, "managed": false, "pid": 0 } }`. Top-level defaults are `enabled: false` and `port: 40000`; the `tor` section tracks Tor enablement, last-used ports, and the managed process. Unknown extra keys already in the file are preserved. |
| cfw data directory's `config.json` | Optional config values: `port`, `probeUrl`, `maxAttempts`, `timeoutSeconds`, `torSocksPort`, and `torControlPort`. |
| cfw data directory's `tor/` folder | Managed Tor files created by `tor enable`: `torrc`, `data/` (including `control_auth_cookie`), and `tor.log`. On Linux and macOS, `tor.stdout.log` and `tor.stderr.log` also capture console output. On Windows, Tor is launched hidden without stream redirection so a detached process cannot hold piped `cfw` output open; `tor.log` is the log to read. |
| cfw data directory's `tor-rotate.log` | Timestamped Tor rotation attempts (`rotate: start`, attempt results, and failures). |
| cfw data directory's `backups/` folder | Identity purge backups plus timestamped `backup-*/` folders containing `auth.json`, `opencode.db`, and `manifest.json` when those source files exist. |
| Engine home's `auth.json` | OpenCode auth file. The `opencode` entry is removed during the free identity purge. |
| Engine home's `opencode.db` | OpenCode SQLite database. Free identity rows are removed during the purge. |

> **Warning:** backups contain credential material (tokens) in plain JSON, and `auth.json` itself holds credentials. Keep these files private, do not share them, and never commit them to a repository.

**Environment overrides**

| Variable | Default | Effect |
| --- | --- | --- |
| `CFW_WARP_CLI` | auto-detected | Explicit path to `warp-cli` (or `warp-cli.exe` on Windows), or a command name. When set, auto-detection is skipped; if it cannot be resolved, `cfw` treats WARP as missing. |
| `CFW_TOR` | auto-detected | Explicit path to `tor` (or `tor.exe` on Windows), or a command name. When set, auto-detection is skipped; if it cannot be resolved, `cfw` treats Tor as missing. |
| `CFW_TOR_COOKIE_FILE` | managed `data/control_auth_cookie` or system cookie path | Explicit Tor control port cookie file used by `tor rotate` for `SIGNAL NEWNYM` authentication. |
| `CFW_DATA_DIR` | Windows: `%APPDATA%\cfw-code`; Linux/macOS: `${XDG_CONFIG_HOME:-~/.config}/cfw-code` | Alternate folder for `egress.json`, `config.json`, `tor/`, `tor-rotate.log`, and `backups/`. |
| `CFW_ENGINE_HOME` | Windows: `~/.local/share/opencode`; Linux/macOS: `${XDG_DATA_HOME:-~/.local/share}/opencode` | Alternate engine home containing `auth.json` and `opencode.db`. |
| `CFW_PORT` | `40000` | Override the configured WARP proxy port. |
| `CFW_PROBE_URL` | `https://cloudflare.com/cdn-cgi/trace` | Override the egress probe URL. |
| `CFW_MAX_ATTEMPTS` | `3` | Override the maximum WARP or Tor rotation attempts (`tor rotate` is clamped to 1-3). |
| `CFW_TIMEOUT_SECONDS` | `8` | Override the egress probe timeout in seconds. |
| `CFW_TOR_SOCKS_PORT` | `9050` | Override the Tor SOCKS5 port. |
| `CFW_TOR_CONTROL_PORT` | `9051` | Override the Tor control port. |

## How it works

1. **Resolve `warp-cli` and `tor`:** `CFW_WARP_CLI` and `CFW_TOR` first, otherwise common platform install folders for WARP and Tor, then `PATH`. Tor is optional; WARP commands require `warp-cli` and Tor commands require `tor` (except `tor rotate` against an external Tor, which only needs its control port and cookie).
2. **Read state:** run `warp-cli --version`/`status` and `tor --version`, map WARP state to `Connected`, `Disconnected`, `Connecting`, `Disconnecting`, `Not registered`, or `Unknown`, check WARP's `127.0.0.1:<port>` listener, and check Tor's SOCKS5 and control listeners (default `127.0.0.1:9050` and `127.0.0.1:9051`).
3. **WARP proxy setup (`enable` and `rotate`):** check registration with `warp-cli registration show`, create one with `warp-cli registration new` when missing, run `warp-cli mode proxy`, `warp-cli proxy port 40000`, and `warp-cli connect`, then wait for WARP to report `Connected` and for the local listener to accept connections.
4. **Egress probe:** run `curl` (or `curl.exe` on Windows) with `-s --max-time <timeout> --connect-timeout 3 --socks5-hostname 127.0.0.1:<port> <probeUrl>` and parse `ip=` and `warp=` from the response. WARP uses the configured WARP port (`40000`); Tor uses the Tor SOCKS5 port (`9050`).
5. **WARP rotation:** loop `disconnect`, `registration delete`, `registration new`, proxy setup, and probe until the IP changes or 3 attempts are used.
6. **Tor lifecycle and rotation:** `tor enable` writes a dedicated `torrc` under the cfw data directory and starts `tor -f <torrc>` detached and hidden on Windows, with output redirected to log files on Linux and macOS, waits for the SOCKS5 listener, verifies any existing SOCKS listener is really Tor (SOCKS5 probe plus control-port authentication or a running cfw-managed pid) before reusing it, stops a cfw-managed Tor on old ports before starting on new ones, and verifies the Tor probe before saving `tor` prefs. Tor SOCKS, Tor control, and WARP proxy ports are cross-checked for collisions at startup, in `Get-TorPorts`, and in `config set`. `tor disable` stops only the managed pid. `tor rotate` authenticates to the control port with any existing cookie candidate, sends `SIGNAL NEWNYM`, falls back to restarting the managed Tor process when control authentication fails, and checks that the new probe IP differs from the starting IP.
7. **Identity purge:** `auth.json` is backed up and edited in place; `opencode.db` is backed up and cleaned by a temporary Python script using the standard library `sqlite3`. The temporary script is deleted afterwards.

## Troubleshooting

| Symptom | Likely cause | Fix |
| --- | --- | --- |
| `Cloudflare WARP not found` box, exit 1 | `warp-cli` was not found in standard locations or on `PATH`, the install prompt was declined, or `CFW_WARP_CLI` does not resolve. | Confirm the install prompt, use the platform command listed in the box, or download WARP from [1.1.1.1](https://1.1.1.1/). When `CFW_WARP_CLI` is set but invalid, fix or unset it because cfw will not attempt an install. |
| Cloudflare WARP installation failed or `warp-cli` is still missing | The package manager failed, the installer needs additional privileges or configuration, or the installed executable was not detected. | Read the installer error shown by cfw. Install manually from [1.1.1.1](https://1.1.1.1/) on Windows/macOS or [Cloudflare packages](https://pkg.cloudflareclient.com/) on Linux, then re-run `cfw status`. On Windows without winget, use the [WARP MSI instructions](https://developers.cloudflare.com/warp-client/get-started/windows/). |
| `rotation refused` box, exit 1 | `warp-cli registration show` mentions `managed`, `mdm`, or `organization`. | `cfw rotate` only rotates personal / free registrations. Run `warp-cli registration show` to confirm, and rotate through your organization's process instead. |
| `Proxy listener is not up on 127.0.0.1:40000` warning after `enable`, or `listener ○ not listening` in `status` | WARP reported `Connected` but the local SOCKS5 listener did not open within 8 s, or another process owns the port. | Check `warp-cli status`. Re-run `cfw enable` (it re-applies `mode proxy`, `proxy port 40000`, `connect`, and waits for the listener). Make sure nothing else is bound to port `40000`. |
| Engine still connects directly | `cfw enable` only saves prefs and prints exports; it does not change environment variables or restart the engine. | Apply the `HTTP_PROXY`, `HTTPS_PROXY`, `ALL_PROXY` exports in the shell that starts the engine, then restart the engine manually. Use `cfw disable` and the unset snippets to return to a direct connection. |
| `Egress probe failed` or curl not found | `curl` is missing, or the probe through the local proxy timed out or returned no `ip=` line. | Confirm `curl` (or `curl.exe` on Windows) is on `PATH`. Test manually: `curl -s --max-time 8 --socks5-hostname 127.0.0.1:40000 https://cloudflare.com/cdn-cgi/trace`. |
| `opencode.db: purge skipped, Python not found`, exit 1 | `opencode.db` exists but no Python executable was found. | Install Python 3 or put `python3`, `python`, or `py` on `PATH`. `auth.json` was still backed up and cleaned; re-run `cfw clear-identity` after installing Python. |
| `rotation failed` box, exit 1 | All 3 attempts failed, the probe failed, or every attempt returned the same egress IP. | Run `cfw status` and confirm WARP is `Connected` and the listener is up, then retry `cfw rotate`. The free identity purge still ran; the result box shows whether it succeeded. |
| `Tor not found` box, exit 1 | `tor` or `tor.exe` was not found in standard locations or on `PATH`, or `CFW_TOR` does not resolve. | Install Tor from [torproject.org](https://www.torproject.org/download/) or your package manager, or point `CFW_TOR` at the Tor executable, then re-run `cfw tor status`. |
| `Tor did not open SOCKS5 port 127.0.0.1:9050` or `Timed out waiting for Tor` | The Tor process exited during startup, another process owns port `9050` or `9051`, or startup was slow. | Read `tor.log` under `%APPDATA%\cfw-code\tor\` (or the Linux/macOS equivalent under the cfw data directory); on Linux and macOS also check `tor.stderr.log` and `tor.stdout.log`. Free the ports or change `torSocksPort` / `torControlPort`, then retry `cfw tor enable`. |
| `Tor egress probe failed` after `tor enable` | The SOCKS5 port opened, but bootstrapping did not finish before the probe retries ended, or `curl` could not resolve through Tor. | Run `cfw tor status`, confirm Tor is still running, check network access to the Tor network, and retry `cfw tor enable`. Prefs are only saved after a successful probe. |
| `tor rotation failed` box, exit 1 | Tor was not listening on SOCKS5, the current or new probe failed, NEWNYM was rejected, or the external Tor control port was unavailable. | Confirm HTTP/SOCKS port with `cfw tor status`. For managed Tor, ensure `control_auth_cookie` exists under the cfw data directory's `tor/data/` folder. For external Tor, enable `ControlPort` and `CookieAuthentication` or set `CFW_TOR_COOKIE_FILE`. Review `tor-rotate.log`. |
| `Tor SOCKS port and control port must differ` | `torSocksPort` and `torControlPort` resolve to the same number. | Set different values with `cfw config set torSocksPort <port>` and `cfw config set torControlPort <port>`, or unset the colliding `CFW_TOR_SOCKS_PORT` / `CFW_TOR_CONTROL_PORT`. |
| Port 40000 busy | Another process is bound to `127.0.0.1:40000`, so WARP cannot use it or `cfw` probes the wrong listener. | Find the owner with `netstat -ano | findstr :40000`, stop that process, then re-run `cfw enable` or `cfw rotate`. `enable` and `rotate` always use port `40000`; `status` uses the port from prefs (default `40000`). |

## Privacy and notes

See [PRIVACY.md](PRIVACY.md) for the full privacy policy and [SECURITY.md](SECURITY.md) for how to report vulnerabilities. Questions and ideas are welcome in [GitHub Discussions](https://github.com/Chandrasen74/cfw-cli/discussions).

- `cfw` runs entirely on your computer. It has no telemetry and never uploads files.
- During normal operation, `cfw` makes the `curl` (or `curl.exe` on Windows) egress probe to `https://cloudflare.com/cdn-cgi/trace` through the local WARP SOCKS5 proxy (`127.0.0.1:40000`) and/or the local Tor SOCKS5 proxy (`127.0.0.1:9050`, or the configured Tor SOCKS port). If you confirm WARP installation, the selected package manager may also contact its configured repositories.
- `cfw` does not download Tor. When `tor enable` starts a managed instance, it runs the local `tor` executable with a `torrc` in the cfw data directory and stores Tor data, cookie, and logs there. Tor connects to the Tor network according to its own configuration.
- `cfw` modifies `auth.json` and `opencode.db` only during `rotate` and `clear-identity`. Whenever it changes those files, it writes a backup to the cfw data directory's `backups/` folder first.
- `cfw` offers to install WARP only after an interactive confirmation. Linux package installation runs through `sudo` and may request elevation.
- Manual only: no watcher, no scheduled task, no auto-rotate, and no shell profile hook. `enable` and `tor enable` do not modify environment variables or restart your engine; they print the exports to apply yourself.
- Backups contain tokens in plain JSON. Keep the cfw data directory's `backups/` folder private and never commit it; `.gitignore` ignores `*.bak` and `backups/`.

## Companion scripts: opencode-free

`opencode-free.sh` is the Linux bash wrapper, and `opencode-free.ps1` is its Windows PowerShell counterpart. Both watch the OpenCode log for free-tier quota errors, rotate the WARP egress IP (up to 2 retries with a cooldown), then restart the app through the proxy. They are automated counterparts to the manual `cfw rotate` command.

Linux usage:
```bash
chmod +x opencode-free.sh
OC_APP=/path/to/opencode ./opencode-free.sh
```

Windows usage:
```powershell
$env:OC_APP = 'C:\Path\To\OpenCode.exe'
powershell -NoProfile -ExecutionPolicy Bypass -File .\opencode-free.ps1
```

Both scripts support `OC_APP`, `OC_WARP`, `OC_LOG`, `OC_PROXY_PORT` (default 40000), `OC_COOLDOWN` (default 45 seconds), and `OC_NO_ROTATE` (set to `1` to disable rotation). The Windows script stores its state and wrapper PID under `%LOCALAPPDATA%\opencode-free` and uses `curl.exe` for the proxy trace.

These scripts require `warp-cli`, curl (`curl.exe` on Windows), and the OpenCode desktop app. The bash script is for Linux; the PowerShell script is the Windows counterpart. They remain WARP-only; use `cfw tor` for manual Tor egress control.

## Repository structure

```text
cfw-cli/
├── assets/
│   └── demo.svg
├── Tests/
│   └── cfw.tests.ps1
├── cfw.ps1
├── cfw-install.ps1
├── opencode-free.sh
├── opencode-free.ps1
├── VERSION
├── README.md
├── LICENSE
└── .gitignore
```

| File | Purpose |
| --- | --- |
| `cfw.ps1` | Main CLI: status, WARP and Tor lifecycle, diagnostic, backup, restore, config, version, completion, and help commands. |
| `Tests/cfw.tests.ps1` | Pester unit tests for Tor prefs, port collision checks, and control-port rotation. Run with `Invoke-Pester ./Tests/cfw.tests.ps1` from Windows PowerShell 5.1 or PowerShell 7+ with Pester 3.4+. |
| `VERSION` | Current cfw release version. |
| `cfw-install.ps1` | Idempotent installer for the `~/.local/bin` shims and platform PATH setup. |
| `opencode-free.sh` | Linux bash wrapper: auto-rotates WARP egress when OpenCode hits free-tier quota (companion to manual `cfw rotate`). |
| `opencode-free.ps1` | Windows PowerShell counterpart to `opencode-free.sh`, with the same quota monitoring and WARP rotation behavior. |
| `README.md` | This documentation. |
| `LICENSE` | MIT license text. |
| `.gitignore` | Ignores generated and runtime artifacts: `*.bak`, `*.tmp`, `*.log`, `backups/`, `target/`, `build/`, `dist/`, `*.exe`, `__pycache__/`, `.DS_Store`, `Thumbs.db`. |
| `assets/demo.svg` | Illustrative terminal screenshot used in this README. |

The `~/.local/bin/cfw` shim is generated on all platforms, and `~/.local/bin/cfw.cmd` is generated on Windows. They are not part of this repository. The shims contain the absolute path to `cfw.ps1`, so re-run the installer after moving the folder.

## License

MIT. See [LICENSE](LICENSE).

Copyright (c) 2026 Chandrasen74.

See also [CONTRIBUTING.md](CONTRIBUTING.md), [SECURITY.md](SECURITY.md), [PRIVACY.md](PRIVACY.md), and [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).

