# Third Party Notices

cfw is a PowerShell script. It does not bundle third-party libraries, but it depends on and interacts with the following external tools and services at runtime.

## External tools

| Tool | Used for | License / terms |
| --- | --- | --- |
| Cloudflare WARP (`warp-cli`) | Connect, disconnect, register, and rotate the WARP identity | Cloudflare WARP client terms (proprietary). |
| OpenCode (`opencode.db`, `auth.json`) | Free-identity purge in `rotate` and `clear-identity` | OpenCode's own license. |
| PowerShell 7+ (`pwsh`) | Runtime on Linux and macOS | MIT License. |
| Windows PowerShell 5.1 | Runtime on Windows | Part of Windows. |
| curl | Egress IP probe through the local WARP proxy | curl license. |
| Python 3 (optional) | Purging rows from `opencode.db` | PSF License. |

## Services

- `https://cloudflare.com/cdn-cgi/trace` is probed through the local WARP proxy to verify the egress IP.
- The optional WARP install commands download WARP from Cloudflare's package repositories.

## Notes

- cfw does not redistribute any of the above. It shells out to them at runtime.
- No model weights, SDKs, or vendored code are included in this repository.