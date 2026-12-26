# Changelog

All notable changes to cfw are documented in this file.

## [v1.7.1] - 2026-12-26

### Fixed
- `cfw opencode start`/`restart` crashed on PowerShell 5.1 due to an empty `ArgumentList` passed to `Start-Process`. Removed the empty argument array so OpenCode launches cleanly.

## [v1.7.0] - 2026-12-26

### Added
- `cfw opencode` subcommand group: `cfw opencode start`, `cfw opencode stop`, `cfw opencode restart` to manage the OpenCode server process (stop then restart so the engine picks up proxy/identity changes).
- Argument completion for `opencode` subcommands (`start`, `stop`, `restart`).

### Changed
- Bumped version to `1.7.0`.

## [v1.6.0] - 2026-12-26

### Added
- `cfw rotate` now also rotates Tor when Tor is installed and listening: requests a new Tor circuit (NEWNYM, with managed Tor restart fallback) and reports both WARP and Tor results side by side (`Via (warp)`, `Via (tor)`, `Tor attempt`).

### Changed
- Bumped version to `1.6.0`.

## [v1.5.0] - 2026-12-26

### Added
- `cfw warp` subcommand group mirroring `cfw tor`: `cfw warp status`, `cfw warp enable`, `cfw warp disable`, `cfw warp rotate` (WARP side of egress; `cfw status` still shows both WARP and Tor side by side).
- Argument completion for `warp` subcommands (`status`, `enable`, `disable`, `rotate`).

### Changed
- Bumped version to `1.5.0`.

## [v1.4.1] - 2026-12-26

### Added
- Auto-install Tor on missing binary: `cfw tor status`, `cfw tor enable`, and `cfw tor rotate` now prompt to install Tor (winget `TorProject.TorBrowser`, Homebrew `tor`, apt/dnf/pacman `tor`) before running, mirroring the WARP install flow.
- `Get-TorInstallCommands`, `Write-TorMissing` (install-commands list), and `Invoke-TorInstallPrompt` helpers.

### Changed
- Bumped version to `1.4.1`.

## [v1.4.0] - 2026-12-26

### Added
- Optional Tor egress alongside Cloudflare WARP: `cfw tor status`, `cfw tor enable`, `cfw tor disable`, and `cfw tor rotate`.
- Managed Tor startup with a dedicated `torrc` under the cfw data directory, SOCKS5 listener on `127.0.0.1:9050`, cookie-authenticated control port on `127.0.0.1:9051`, and log files.
- Tor egress probe through `curl --socks5-hostname` against the local Tor SOCKS5 port, separate from the WARP probe.
- `cfw status` now shows WARP and Tor side by side, including Tor binary, version, listener state, Tor egress IP, and prefs.
- `cfw status --json` now includes `torInstalled`, `torRunning`, `torEgressIp`, `torSocksPort`, `torControlPort`, `torEnabled`, and a nested `tor` object.
- `cfw tor rotate` sends `SIGNAL NEWNYM` through the Tor control port (cookie auth), falls back to restarting a cfw-managed Tor process when control auth is unavailable, verifies a changed egress IP, and logs attempts to `tor-rotate.log`.
- `egress.json` now stores a `tor` section (`enabled`, `port`, `socksPort`, `controlPort`, `managed`, `pid`) alongside the existing WARP prefs.
- Config keys `torSocksPort` (default `9050`) and `torControlPort` (default `9051`), plus `CFW_TOR`, `CFW_TOR_SOCKS_PORT`, `CFW_TOR_CONTROL_PORT`, and `CFW_TOR_COOKIE_FILE` environment overrides.
- `doctor`, `help`, and PowerShell completion now cover Tor, including missing-binary install hints for torproject.org.
- `.gitignore` entries for `target/`, `build/`, `dist/`, and `*.exe`.

### Changed
- `cfw.ps1` is saved as UTF-8 with BOM and CRLF line endings for Windows PowerShell 5.1 parsing.
- Bumped version to `1.4.0`.

### Fixed
- `cfw tor enable` now verifies that a listener already on the SOCKS port is really Tor (SOCKS5 probe plus control-port authentication or a running cfw-managed pid) before enabling Tor prefs, and rejects unverified listeners with a clear warning and exit 1.
- Tor SOCKS, Tor control, and WARP proxy ports are cross-checked at startup, in `Get-TorPorts`, and in `cfw config set`; colliding saved config values reset to defaults so saved prefs apply again.
- Changing Tor ports stops any cfw-managed Tor running on the old ports before starting on the new ports.
- A control-only Tor listener is no longer counted as running; egress requires the SOCKS5 listener.
- Control-port rotation tries every existing cookie file instead of stopping at the first one that fails authentication.
- `cfw tor rotate` no longer requires the Tor binary for external Tor control-port rotation; the binary is only needed for the managed restart fallback.
- A failed managed Tor restart now marks Tor disabled and clears the saved pid in prefs.
- Removed the dead `where.exe` discovery fallbacks for Windows PowerShell 5.1.
- `doctor` accepts PowerShell 5.1+ and the README no longer claims PowerShell 7+ is required.
- Added Pester tests under `Tests/cfw.tests.ps1`.

## [v1.2.0] - 2026-12-25

### Added
- One-line install command in README.
- GitHub Actions workflow that builds Windows `.exe` (PS2EXE), Linux `.deb`, macOS `.pkg`, and a cross-platform zip on release.
- Community health files: SECURITY.md, PRIVACY.md, CONTRIBUTING.md, THIRD_PARTY_NOTICES.md.
- Issue, PR, and discussion templates, plus dependabot.
- `.editorconfig`, `CODE_OF_CONDUCT.md`.

## [v1.1.0] - 2026-12-25

### Added
- Cross-platform support: Linux and macOS (PowerShell 7+).
- Optional Cloudflare WARP auto-install prompt (winget, brew, apt, dnf, pacman), default No.
- WARP auto-detection and platform PATH setup per OS.

## [v1.0.0] - 2026-12-25

### Added
- Initial release of cfw: `status`, `enable`, `disable`, `rotate`, `clear-identity`, `help`.
- Idempotent installer (`cfw-install.ps1`) with cmd/PowerShell and bash/Git Bash shims.
- Demo SVG and README.
- MIT license.