<#
.SYNOPSIS
    Installs the cfw CLI shims into ~/.local/bin and adds that folder to PATH.
.DESCRIPTION
    Creates a cfw.cmd shim on Windows and a cfw bash shim on all platforms.
    Registers ~/.local/bin in the Windows user PATH or Unix shell profiles.
    Idempotent: safe to re-run after moving the cfw-cli folder.
#>

$ErrorActionPreference = 'Stop'
if (-not ($IsLinux -or $IsMacOS)) {
    try {
        [Console]::OutputEncoding = New-Object System.Text.UTF8Encoding($false)
    } catch { }
}
$script:OnWindows = -not ($IsLinux -or $IsMacOS)
$script:OnLinux = [bool]$IsLinux
$script:OnMac = [bool]$IsMacOS

function Write-Ok {
    param([string]$Text)
    Write-Host '  ✓ ' -NoNewline -ForegroundColor 'Green'
    Write-Host $Text -ForegroundColor 'White'
}

function Write-Warn {
    param([string]$Text)
    Write-Host '  ! ' -NoNewline -ForegroundColor 'Yellow'
    Write-Host $Text -ForegroundColor 'Yellow'
}

function Write-Fail {
    param([string]$Text)
    Write-Host '  ✗ ' -NoNewline -ForegroundColor 'Red'
    Write-Host $Text -ForegroundColor 'Red'
}

function Write-Detail {
    param([string]$Text)
    Write-Host ('      -> ' + $Text) -ForegroundColor 'DarkGray'
}

function ConvertTo-BashLiteral {
    param([string]$Text)
    return "'" + $Text.Replace("'", "'\''") + "'"
}

function Add-UnixPathBlock {
    param([string]$ProfilePath, [switch]$Create)
    if (-not (Test-Path -LiteralPath $ProfilePath -PathType Leaf)) {
        if (-not $Create) { return }
        $parent = Split-Path -Parent $ProfilePath
        if (-not (Test-Path -LiteralPath $parent -PathType Container)) {
            $null = New-Item -ItemType Directory -Path $parent -Force
        }
        [System.IO.File]::WriteAllText($ProfilePath, '', $script:Utf8NoBom)
    }
    $existing = [System.IO.File]::ReadAllText($ProfilePath)
    if ($existing.Contains('# >>> cfw PATH >>>')) { return }
    $separator = ''
    if ($existing -and -not ($existing.EndsWith("`n") -or $existing.EndsWith("`r"))) { $separator = "`n" }
    $block = "# >>> cfw PATH >>>`nexport PATH=`"`$HOME/.local/bin:`$PATH`"`n# <<< cfw PATH >>>`n"
    [System.IO.File]::WriteAllText($ProfilePath, ($existing + $separator + $block), $script:Utf8NoBom)
    Write-Ok ('Added ~/.local/bin to ' + $ProfilePath)
}

$scriptDir = $PSScriptRoot
if (-not $scriptDir) { $scriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path }
$cfwScript = Join-Path $scriptDir 'cfw.ps1'

Write-Host ''
Write-Host '  cfw' -NoNewline -ForegroundColor 'Cyan'
Write-Host '  ›  ' -NoNewline -ForegroundColor 'DarkGray'
Write-Host 'install' -NoNewline -ForegroundColor 'White'
Write-Host ''
Write-Host '  Install shims into ~/.local/bin and register it on PATH' -ForegroundColor 'DarkGray'
Write-Host ''

if (-not (Test-Path -LiteralPath $cfwScript -PathType Leaf)) {
    Write-Fail ('cfw.ps1 not found next to cfw-install.ps1 (' + $cfwScript + ')')
    Write-Host ''
    exit 1
}
$cfwScript = (Resolve-Path -LiteralPath $cfwScript).Path

$binDir = Join-Path (Join-Path $HOME '.local') 'bin'
if (-not (Test-Path -LiteralPath $binDir)) {
    try {
        $null = New-Item -ItemType Directory -Path $binDir -Force
        Write-Ok ('Created ' + $binDir)
    } catch {
        Write-Fail ('Could not create ' + $binDir + ': ' + $_.Exception.Message)
        Write-Host ''
        exit 1
    }
} else {
    Write-Ok ('Using ' + $binDir)
}

$separator = [string][System.IO.Path]::PathSeparator
$trimChars = [char[]]@([System.IO.Path]::DirectorySeparatorChar, [System.IO.Path]::AltDirectorySeparatorChar)
$binNorm = $binDir.TrimEnd($trimChars)
$script:Utf8NoBom = New-Object System.Text.UTF8Encoding($false)
$psCommand = Get-Command 'pwsh' -ErrorAction SilentlyContinue
if (-not $psCommand -and $script:OnWindows) { $psCommand = Get-Command 'powershell' -ErrorAction SilentlyContinue }
if ($psCommand -and $psCommand.Source) {
    $psExe = $psCommand.Source
} elseif ($script:OnWindows) {
    $psExe = 'powershell'
} else {
    $psExe = 'pwsh'
}

if ($script:OnWindows) {
    $userPath = [Environment]::GetEnvironmentVariable('Path', 'User')
    $userEntries = @()
    if ($userPath) {
        $userEntries = @($userPath -split ';' | Where-Object { $_ -and $_.Trim() } | ForEach-Object { $_.Trim().TrimEnd($trimChars) })
    }
    if ($userEntries -contains $binNorm) {
        Write-Ok ('Already on user PATH: ' + $binDir)
    } else {
        try {
            $newUserPath = $binDir
            if ($userPath -and $userPath.Trim()) { $newUserPath = $userPath.TrimEnd(';') + ';' + $binDir }
            [Environment]::SetEnvironmentVariable('Path', $newUserPath, 'User')
            Write-Ok ('Added to user PATH: ' + $binDir)
            Write-Detail 'Open a new terminal to pick up the PATH change'
        } catch {
            Write-Warn ('Could not update user PATH: ' + $_.Exception.Message)
            Write-Detail ('Add this folder manually: ' + $binDir)
        }
    }
    $sessionEntries = @($env:Path -split ';' | Where-Object { $_ -and $_.Trim() } | ForEach-Object { $_.Trim().TrimEnd($trimChars) })
    if ($sessionEntries -notcontains $binNorm) {
        if ($env:Path) { $env:Path = $env:Path.TrimEnd(';') + ';' + $binDir }
        else { $env:Path = $binDir }
    }
} else {
    Add-UnixPathBlock -ProfilePath (Join-Path $HOME '.profile') -Create
    foreach ($profileName in @('.bashrc', '.zshrc')) {
        $profilePath = Join-Path $HOME $profileName
        if (Test-Path -LiteralPath $profilePath -PathType Leaf) {
            Add-UnixPathBlock -ProfilePath $profilePath
        }
    }
    $sessionEntries = @($env:PATH -split [regex]::Escape($separator) | Where-Object { $_ -and $_.Trim() } | ForEach-Object { $_.TrimEnd($trimChars) })
    if ($sessionEntries -notcontains $binNorm) {
        if ($env:PATH) { $env:PATH = $env:PATH.TrimEnd($separator) + $separator + $binDir }
        else { $env:PATH = $binDir }
    }
    Write-Detail 'Open a new shell or source ~/.profile to pick up the PATH change'
}

if ($script:OnWindows) {
    $cmdPath = Join-Path $binDir 'cfw.cmd'
    $cmdContent = "@echo off`r`n`"$psExe`" -NoProfile -ExecutionPolicy Bypass -File `"$cfwScript`" %*`r`nexit /b %ERRORLEVEL%`r`n"
    try {
        [System.IO.File]::WriteAllText($cmdPath, $cmdContent, [System.Text.Encoding]::ASCII)
        Write-Ok ('Installed ' + $cmdPath)
        Write-Detail ('"' + $psExe + '" -NoProfile -ExecutionPolicy Bypass -File "' + $cfwScript + '" %*')
    } catch {
        Write-Fail ('Could not write ' + $cmdPath + ': ' + $_.Exception.Message)
        Write-Host ''
        exit 1
    }
}

$bashPath = Join-Path $binDir 'cfw'
$cfwForBash = $cfwScript -replace '\\', '/'
$psForBash = $psExe -replace '\\', '/'
$bashContent = "#!/usr/bin/env bash`n# cfw shim generated by cfw-install.ps1.`nexec $(ConvertTo-BashLiteral $psForBash) -NoProfile -ExecutionPolicy Bypass -File $(ConvertTo-BashLiteral $cfwForBash) `"`$@`"`n"
try {
    [System.IO.File]::WriteAllText($bashPath, $bashContent, $script:Utf8NoBom)
    if (-not $script:OnWindows) {
        $chmod = Get-Command 'chmod' -ErrorAction SilentlyContinue
        if (-not $chmod) { throw 'chmod was not found' }
        & $chmod.Source '+x' $bashPath
        if ($LASTEXITCODE -ne 0) { throw ('chmod exited with code ' + $LASTEXITCODE) }
    }
    Write-Ok ('Installed ' + $bashPath)
    Write-Detail ('bash shim uses ' + $psExe + ' to run cfw.ps1')
} catch {
    Write-Fail ('Could not write or make executable ' + $bashPath + ': ' + $_.Exception.Message)
    Write-Host ''
    exit 1
}

try {
    if ($script:OnWindows) {
        $null = & cmd.exe /d /c "`"$cmdPath`" --help >nul 2>&1"
        $checkName = 'cfw.cmd'
    } else {
        $null = & bash $bashPath --help
        $checkName = 'cfw'
    }
    if ($LASTEXITCODE -eq 0) {
        Write-Ok ('Self-check: ' + $checkName + ' --help exits 0')
    } else {
        Write-Warn ('Self-check: ' + $checkName + ' --help exited with code ' + $LASTEXITCODE)
    }
} catch {
    Write-Warn ('Self-check could not run: ' + $_.Exception.Message)
}

Write-Host ''
Write-Host '  Done. ' -NoNewline -ForegroundColor 'Green'
Write-Host 'Open a new terminal (or use this one), then run:' -ForegroundColor 'White'
Write-Host '    cfw --help' -ForegroundColor 'Cyan'
Write-Host '    cfw status' -ForegroundColor 'Cyan'
Write-Host ''
exit 0
