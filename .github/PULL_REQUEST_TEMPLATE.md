## Summary

Describe what this PR changes and why.

## Type of change

- [ ] Bug fix
- [ ] Feature
- [ ] Documentation
- [ ] Refactor / hygiene
- [ ] Build / CI

## Testing

- [ ] `powershell.exe -NoProfile -ExecutionPolicy Bypass -File cfw.ps1 --help` (exit 0)
- [ ] `powershell.exe -NoProfile -ExecutionPolicy Bypass -File cfw.ps1 status` (exit 0, read-only)
- [ ] Parse check with `[System.Management.Automation.Language.Parser]::ParseFile` (0 errors)
- [ ] Manually tested on the target OS (describe)
- [ ] Did not run `enable`, `disable`, `rotate`, or `clear-identity` against a real profile, or documented that you did

## Checklist

- [ ] Changes are scoped and explained
- [ ] Docs/README updated if behavior or setup changed
- [ ] No secrets, API keys, tokens, or personal data committed
- [ ] No em dashes in outgoing text
- [ ] Scripts remain UTF-8 with BOM and CRLF