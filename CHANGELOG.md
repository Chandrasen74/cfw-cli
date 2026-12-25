# Changelog

All notable changes to cfw are documented in this file.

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