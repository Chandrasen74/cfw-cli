<#
.SYNOPSIS
    cfw - cfw Code Egress CLI.
.DESCRIPTION
    Manual egress control for Cloudflare WARP + Tor + OpenCode on Windows, Linux, and macOS.
    Commands: status, enable, disable, rotate, clear-identity, doctor, version, backup, restore, config, completion, tor (status, enable, disable, rotate), warp (status, enable, disable, rotate), opencode (start, stop, restart), help.
.NOTES
    Manual only: no auto-rotate, no shell profile hook. WARP and Tor installs require confirmation.
    Tor is optional: cfw runs tor with its own torrc when it starts a managed instance.
    Engine DB path defaults to ~/.local/share/opencode/opencode.db.
    Optional environment overrides: CFW_WARP_CLI, CFW_TOR, CFW_DATA_DIR, CFW_ENGINE_HOME.
#>

$ErrorActionPreference = 'Stop'

if (-not ($IsLinux -or $IsMacOS)) {
    try {
        [Console]::OutputEncoding = New-Object System.Text.UTF8Encoding($false)
        $OutputEncoding = [Console]::OutputEncoding
    } catch { }
}

$script:OnWindows = -not ($IsLinux -or $IsMacOS)
$script:OnLinux = [bool]$IsLinux
$script:OnMac = [bool]$IsMacOS

# ---------------------------------------------------------------------------
# Paths
# ---------------------------------------------------------------------------

if ($env:CFW_DATA_DIR) {
    $DataDir = $env:CFW_DATA_DIR
} elseif ($script:OnWindows) {
    $DataDir = Join-Path $env:APPDATA 'cfw-code'
} elseif ($env:XDG_CONFIG_HOME) {
    $DataDir = Join-Path $env:XDG_CONFIG_HOME 'cfw-code'
} else {
    $DataDir = Join-Path $HOME '.config/cfw-code'
}
$PrefsFile = Join-Path $DataDir 'egress.json'
$BackupDir = Join-Path $DataDir 'backups'
$ConfigFile = Join-Path $DataDir 'config.json'
$TorDir = Join-Path $DataDir 'tor'
$TorDataDir = Join-Path $TorDir 'data'
$TorRcFile = Join-Path $TorDir 'torrc'
$TorDaemonLog = Join-Path $TorDir 'tor.log'
$TorStdoutLog = Join-Path $TorDir 'tor.stdout.log'
$TorErrorLog = Join-Path $TorDir 'tor.stderr.log'
$TorAttemptLog = Join-Path $DataDir 'tor-rotate.log'
$script:Version = '1.4.0'
$script:Config = [ordered]@{
    port = 40000
    probeUrl = 'https://cloudflare.com/cdn-cgi/trace'
    maxAttempts = 3
    timeoutSeconds = 8
    torSocksPort = 9050
    torControlPort = 9051
}
$script:ConfigExplicit = @{}
if (Test-Path -LiteralPath $ConfigFile -PathType Leaf) {
    try {
        $configFromFile = Get-Content -LiteralPath $ConfigFile -Raw | ConvertFrom-Json
        foreach ($key in @('port', 'probeUrl', 'maxAttempts', 'timeoutSeconds', 'torSocksPort', 'torControlPort')) {
            $property = $configFromFile.PSObject.Properties[$key]
            if ($null -ne $property) { $script:Config[$key] = $property.Value; $script:ConfigExplicit[$key] = $true }
        }
    } catch { }
}
$validatedNumber = 0
if (-not [int]::TryParse([string]$script:Config.port, [ref]$validatedNumber) -or $validatedNumber -lt 1 -or $validatedNumber -gt 65535) { $script:Config.port = 40000; $script:ConfigExplicit.Remove('port') } else { $script:Config.port = $validatedNumber }
if (-not [int]::TryParse([string]$script:Config.maxAttempts, [ref]$validatedNumber) -or $validatedNumber -lt 1) { $script:Config.maxAttempts = 3 } else { $script:Config.maxAttempts = $validatedNumber }
if (-not [int]::TryParse([string]$script:Config.timeoutSeconds, [ref]$validatedNumber) -or $validatedNumber -lt 1) { $script:Config.timeoutSeconds = 8 } else { $script:Config.timeoutSeconds = $validatedNumber }
if (-not [string]$script:Config.probeUrl) { $script:Config.probeUrl = 'https://cloudflare.com/cdn-cgi/trace' }
if (-not [int]::TryParse([string]$script:Config.torSocksPort, [ref]$validatedNumber) -or $validatedNumber -lt 1 -or $validatedNumber -gt 65535) { $script:Config.torSocksPort = 9050; $script:ConfigExplicit.Remove('torSocksPort') } else { $script:Config.torSocksPort = $validatedNumber }
if (-not [int]::TryParse([string]$script:Config.torControlPort, [ref]$validatedNumber) -or $validatedNumber -lt 1 -or $validatedNumber -gt 65535) { $script:Config.torControlPort = 9051; $script:ConfigExplicit.Remove('torControlPort') } else { $script:Config.torControlPort = $validatedNumber }
# Tor ports must not collide with each other or with the WARP proxy port.
# On collision reset the key to its default and drop the explicit flag so saved prefs apply again.
if ($script:Config.torSocksPort -eq $script:Config.torControlPort -or $script:Config.torSocksPort -eq $script:Config.port) {
    $script:Config.torSocksPort = 9050
    $script:ConfigExplicit.Remove('torSocksPort')
}
if ($script:Config.torControlPort -eq $script:Config.torSocksPort -or $script:Config.torControlPort -eq $script:Config.port) {
    $script:Config.torControlPort = 9051
    $script:ConfigExplicit.Remove('torControlPort')
}
if ($script:Config.port -eq $script:Config.torSocksPort -or $script:Config.port -eq $script:Config.torControlPort) {
    $script:Config.port = 40000
    $script:ConfigExplicit.Remove('port')
}

if ($env:CFW_ENGINE_HOME) {
    $EngineHome = $env:CFW_ENGINE_HOME
} elseif ($script:OnWindows) {
    $EngineHome = Join-Path $HOME '.local\share\opencode'
} elseif ($env:XDG_DATA_HOME) {
    $EngineHome = Join-Path $env:XDG_DATA_HOME 'opencode'
} else {
    $EngineHome = Join-Path $HOME '.local/share/opencode'
}
$AuthFile = Join-Path $EngineHome 'auth.json'
$DbFile = Join-Path $EngineHome 'opencode.db'

# ---------------------------------------------------------------------------
# Console helpers: segments, rows, boxes, colors
# ---------------------------------------------------------------------------

function Test-InteractiveOutput {
    try {
        if ([Console]::IsOutputRedirected) { return $false }
        if ($Host.Name -ne 'ConsoleHost') { return $false }
        return $true
    } catch {
        return $false
    }
}

function Get-ConsoleWidth {
    try {
        $w = [int]$Host.UI.RawUI.WindowSize.Width
        if ($w -ge 50) { return $w }
    } catch { }
    try {
        $w = [int][Console]::WindowWidth
        if ($w -ge 50) { return $w }
    } catch { }
    return 100
}

function Test-IsSegment {
    param($Item)
    return ($Item -is [System.Collections.IDictionary])
}

function Get-SegmentText {
    param($Segment)
    if ($null -eq $Segment) { return '' }
    if ($Segment -is [string]) { return $Segment }
    if (Test-IsSegment $Segment) {
        if ($Segment.Contains('Text')) { return [string]$Segment['Text'] }
        return ''
    }
    return [string]$Segment
}

function Get-RowText {
    param($Row)
    if ($null -eq $Row) { return '' }
    if ($Row -is [string]) { return $Row }
    if (Test-IsSegment $Row) { return (Get-SegmentText -Segment $Row) }
    $sb = New-Object System.Text.StringBuilder
    foreach ($seg in $Row) { [void]$sb.Append((Get-SegmentText -Segment $seg)) }
    return $sb.ToString()
}

function Write-Segment {
    param($Segment, [string]$BaseColor = 'White')
    if ($null -eq $Segment) { return }
    if ($Segment -is [string]) {
        Write-Host $Segment -NoNewline -ForegroundColor $BaseColor
        return
    }
    if (Test-IsSegment $Segment) {
        $color = $BaseColor
        if ($Segment.Contains('Color') -and $Segment['Color']) { $color = [string]$Segment['Color'] }
        $text = ''
        if ($Segment.Contains('Text')) { $text = [string]$Segment['Text'] }
        Write-Host $text -NoNewline -ForegroundColor $color
        return
    }
    Write-Host ([string]$Segment) -NoNewline -ForegroundColor $BaseColor
}

function Write-Box {
    param(
        [string]$Title = '',
        [object[]]$Rows = @(),
        [int]$Width = 0,
        [int]$MinWidth = 64,
        [int]$MaxWidth = 96,
        [string]$BorderColor = 'DarkCyan',
        [string]$TitleColor = 'Cyan'
    )
    $consoleWidth = Get-ConsoleWidth
    $cap = [Math]::Min($MaxWidth, [Math]::Max(48, $consoleWidth - 2))
    $maxRow = 0
    foreach ($r in $Rows) {
        $len = (Get-RowText -Row $r).Length
        if ($len -gt $maxRow) { $maxRow = $len }
    }
    if ($maxRow + 4 -gt $cap) { $cap = [Math]::Min($maxRow + 4, [Math]::Max(48, $consoleWidth - 2)) }
    $computed = [Math]::Max($MinWidth, [Math]::Max($maxRow + 4, $Title.Length + 7))
    if ($Width -le 0) {
        $Width = [Math]::Min($computed, $cap)
    } else {
        $Width = [Math]::Min([Math]::Max($Width, 20), $cap)
    }
    $inner = $Width - 4
    if ($Title) {
        $dashCount = $Width - 5 - $Title.Length
        if ($dashCount -lt 0) { $dashCount = 0 }
        Write-Host '╭─ ' -NoNewline -ForegroundColor $BorderColor
        Write-Host $Title -NoNewline -ForegroundColor $TitleColor
        Write-Host (' ' + ('─' * $dashCount) + '╮') -ForegroundColor $BorderColor
    } else {
        Write-Host ('╭' + ('─' * ($Width - 2)) + '╮') -ForegroundColor $BorderColor
    }
    foreach ($row in $Rows) {
        $text = Get-RowText -Row $row
        $len = $text.Length
        Write-Host '│ ' -NoNewline -ForegroundColor $BorderColor
        if ($null -ne $row) {
            if ($row -is [string] -or (Test-IsSegment -Item $row)) {
                Write-Segment -Segment $row -BaseColor 'White'
            } else {
                foreach ($seg in $row) { Write-Segment -Segment $seg -BaseColor 'White' }
            }
        }
        $pad = $inner - $len
        if ($pad -gt 0) { Write-Host (' ' * $pad) -NoNewline }
        Write-Host ' │' -ForegroundColor $BorderColor
    }
    Write-Host ('╰' + ('─' * ($Width - 2)) + '╯') -ForegroundColor $BorderColor
}

function New-SectionRow {
    param([string]$Text, [string]$Color = 'Cyan')
    return @{ Text = ('  ' + $Text); Color = $Color }
}

function New-KeyValueRow {
    param(
        [string]$Label,
        [object]$Value,
        [int]$LabelWidth = 12,
        [string]$LabelColor = 'DarkGray'
    )
    $row = @()
    $row += @{ Text = ('  ' + $Label.PadRight($LabelWidth)); Color = $LabelColor }
    if ($null -eq $Value) {
        $row += @{ Text = ''; Color = 'White' }
    } elseif ($Value -is [string]) {
        $row += @{ Text = $Value; Color = 'White' }
    } elseif (Test-IsSegment $Value) {
        $row += $Value
    } else {
        foreach ($seg in $Value) {
            if ($seg -is [string]) { $row += @{ Text = $seg; Color = 'White' } } else { $row += $seg }
        }
    }
    return ,$row
}

function Write-CommandHeader {
    param([string]$Name, [string]$Subtitle = '')
    Write-Host ''
    Write-Host '  cfw' -NoNewline -ForegroundColor 'Cyan'
    Write-Host '  ›  ' -NoNewline -ForegroundColor 'DarkGray'
    Write-Host $Name -NoNewline -ForegroundColor 'White'
    Write-Host ''
    if ($Subtitle) { Write-Host ('  ' + $Subtitle) -ForegroundColor 'DarkGray' }
    Write-Host ''
}

function Write-SectionLabel {
    param([string]$Text, [int]$Indent = 2)
    $pad = ' ' * $Indent
    Write-Host ($pad + $Text.ToUpperInvariant()) -ForegroundColor 'Cyan'
    Write-Host ($pad + ('-' * [Math]::Max(12, $Text.Length))) -ForegroundColor 'DarkGray'
}

function Get-BriefText {
    param([string]$Text, [int]$MaxLength = 60)
    if (-not $Text) { return '' }
    $lines = @($Text -split "\r?\n" | Where-Object { $_.Trim() } | Select-Object -First 1)
    if ($lines.Count -eq 0) { return '' }
    $line = $lines[0].Trim()
    if ($line.Length -gt $MaxLength) {
        if ($MaxLength -lt 8) { return $line.Substring(0, $MaxLength) }
        return ($line.Substring(0, $MaxLength - 3) + '...')
    }
    return $line
}

function Write-AttemptHeader {
    param([int]$Attempt, [int]$Total)
    Write-Host ''
    $label = ' Attempt {0} of {1} ' -f $Attempt, $Total
    $fill = 62 - (2 + 2 + $label.Length)
    if ($fill -lt 4) { $fill = 4 }
    Write-Host '  --' -NoNewline -ForegroundColor 'DarkCyan'
    Write-Host $label -NoNewline -ForegroundColor 'Cyan'
    Write-Host ('-' * $fill) -ForegroundColor 'DarkCyan'
}

function Write-Step {
    param(
        [ValidateSet('ok', 'fail', 'warn', 'info')]
        [string]$Kind,
        [string]$Text,
        [string]$Detail = '',
        [int]$Indent = 2
    )
    $pad = ' ' * $Indent
    switch ($Kind) {
        'ok' { $glyph = '✓'; $color = 'Green'; $textColor = 'White' }
        'fail' { $glyph = '✗'; $color = 'Red'; $textColor = 'Red' }
        'warn' { $glyph = '!'; $color = 'Yellow'; $textColor = 'Yellow' }
        default { $glyph = '·'; $color = 'Cyan'; $textColor = 'Gray' }
    }
    Write-Host ($pad + $glyph + ' ') -NoNewline -ForegroundColor $color
    Write-Host $Text -ForegroundColor $textColor
    if ($Detail) { Write-Detail -Text $Detail -Indent ($Indent + 4) }
}

function Write-Detail {
    param([string]$Text, [int]$Indent = 6, [string]$Color = 'DarkGray')
    if (-not $Text) { return }
    $pad = ' ' * $Indent
    $lines = @($Text -split "\r?\n" | Where-Object { $_.Trim() } | Select-Object -First 4)
    foreach ($line in $lines) {
        Write-Host ($pad + '· ' + $line.Trim()) -ForegroundColor $Color
    }
}

function Write-Hint {
    param([string]$Text, [int]$Indent = 4)
    Write-Host ((' ' * $Indent) + $Text) -ForegroundColor 'DarkGray'
}

function Write-AutoNote {
    Write-Host ''
    Write-Host '  ! ' -NoNewline -ForegroundColor 'Yellow'
    Write-Host '--auto is accepted for compatibility only. Auto-rotate is manual: run "cfw rotate" yourself.' -ForegroundColor 'Yellow'
}

function Format-CompactPath {
    param([string]$Path)
    if (-not $Path) { return '' }
    $p = $Path
    $prefixes = @()
    if ($script:OnWindows) {
        $prefixes += @{ Root = $env:ProgramFiles; Token = '%ProgramFiles%' }
        $prefixes += @{ Root = ${env:ProgramFiles(x86)}; Token = '%ProgramFiles(x86)%' }
        $prefixes += @{ Root = $env:LOCALAPPDATA; Token = '%LOCALAPPDATA%' }
        $prefixes += @{ Root = $env:APPDATA; Token = '%APPDATA%' }
    }
    $prefixes += @{ Root = $HOME; Token = '~' }
    $comparison = [System.StringComparison]::Ordinal
    if ($script:OnWindows) { $comparison = [System.StringComparison]::OrdinalIgnoreCase }
    foreach ($item in $prefixes) {
        $root = $item.Root
        if ($root -and $p.StartsWith($root, $comparison)) {
            $rest = $p.Substring($root.Length)
            if ($rest -eq '') { return $item.Token }
            if ($rest.StartsWith('\') -or $rest.StartsWith('/')) { return ($item.Token + $rest) }
        }
    }
    return $p
}

function Format-Size {
    param([long]$Bytes)
    if ($Bytes -ge 1GB) { return ('{0:n2} GB' -f ($Bytes / 1GB)) }
    if ($Bytes -ge 1MB) { return ('{0:n1} MB' -f ($Bytes / 1MB)) }
    if ($Bytes -ge 1KB) { return ('{0:n1} KB' -f ($Bytes / 1KB)) }
    return ('{0} B' -f $Bytes)
}

# ---------------------------------------------------------------------------
# Spinner / progress
# ---------------------------------------------------------------------------

$script:SpinnerFrames = @('⠋', '⠙', '⠹', '⠸', '⠼', '⠴', '⠦', '⠧', '⠇', '⠏')

function Wait-Spinner {
    param(
        [string]$Label,
        [scriptblock]$Condition,
        [int]$TimeoutSec = 30,
        [string]$DoneLabel = '',
        [int]$PollMs = 400,
        [int]$Indent = 2,
        [switch]$Silent
    )
    if (-not $DoneLabel) { $DoneLabel = $Label }
    $pad = ' ' * $Indent
    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    $interactive = Test-InteractiveOutput
    $frame = 0
    $lastPoll = -1000000.0
    $done = $false
    $failed = $false
    $errorText = ''
    try {
        while ($true) {
            $ms = $sw.Elapsed.TotalMilliseconds
            if (($ms - $lastPoll) -ge $PollMs) {
                $lastPoll = $ms
                try {
                    if (& $Condition) { $done = $true; break }
                } catch {
                    $failed = $true
                    $errorText = $_.Exception.Message
                    break
                }
                if ($sw.Elapsed.TotalSeconds -ge $TimeoutSec) { break }
            }
            if ($interactive) {
                $line = '{0}{1} {2}  {3:n1}s' -f $pad, $script:SpinnerFrames[$frame % $script:SpinnerFrames.Count], $Label, $sw.Elapsed.TotalSeconds
                if ($line.Length -lt 80) { $line = $line.PadRight(80) }
                Write-Host ("`r" + $line) -NoNewline -ForegroundColor 'DarkGray'
                Start-Sleep -Milliseconds 75
                $frame++
            } else {
                Start-Sleep -Milliseconds ([Math]::Min($PollMs, 200))
            }
        }
    } finally {
        if ($interactive) {
            Write-Host ("`r" + (' ' * 82) + "`r") -NoNewline
        }
    }
    $secs = $sw.Elapsed.TotalSeconds
    if ($done) {
        if (-not $Silent) {
            Write-Host ($pad + '✓ ') -NoNewline -ForegroundColor 'Green'
            Write-Host $DoneLabel -NoNewline -ForegroundColor 'White'
            Write-Host ('  ({0:n1}s)' -f $secs) -ForegroundColor 'DarkGray'
        }
        return $true
    }
    if ($failed) {
        Write-Host ($pad + '✗ ') -NoNewline -ForegroundColor 'Red'
        Write-Host ('{0} failed: {1}' -f $Label, $errorText) -ForegroundColor 'Red'
        return $false
    }
    Write-Host ($pad + '✗ ') -NoNewline -ForegroundColor 'Red'
    Write-Host ('{0} (timed out after {1}s)' -f $Label, $TimeoutSec) -ForegroundColor 'Red'
    return $false
}

function Show-Pause {
    param([int]$Seconds = 2, [string]$Label = 'Waiting', [int]$Indent = 2)
    if ($Seconds -le 0) { return }
    if (-not (Test-InteractiveOutput)) {
        Start-Sleep -Seconds $Seconds
        return
    }
    $pad = ' ' * $Indent
    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    $frame = 0
    while ($sw.Elapsed.TotalSeconds -lt $Seconds) {
        $remaining = [int][Math]::Ceiling($Seconds - $sw.Elapsed.TotalSeconds)
        if ($remaining -lt 1) { $remaining = 1 }
        $line = '{0}{1} {2}  {3}s' -f $pad, $script:SpinnerFrames[$frame % $script:SpinnerFrames.Count], $Label, $remaining
        if ($line.Length -lt 80) { $line = $line.PadRight(80) }
        Write-Host ("`r" + $line) -NoNewline -ForegroundColor 'DarkGray'
        Start-Sleep -Milliseconds 90
        $frame++
    }
    Write-Host ("`r" + (' ' * 82) + "`r") -NoNewline
}

# ---------------------------------------------------------------------------
# Process helpers
# ---------------------------------------------------------------------------

function ConvertTo-ArgumentString {
    param([string[]]$Arguments)
    if (-not $Arguments -or $Arguments.Count -eq 0) { return '' }
    $parts = @()
    foreach ($a in $Arguments) {
        if ($null -eq $a) { continue }
        $text = [string]$a
        if ($text.Length -eq 0) { $parts += '""'; continue }
        if ($text -match '[\s"]') {
            $escaped = $text -replace '(\\*)"', '$1$1\"'
            $escaped = $escaped -replace '(\\+)$', '$1$1'
            $parts += ('"' + $escaped + '"')
        } else {
            $parts += $text
        }
    }
    return ($parts -join ' ')
}

function Start-CapturedProcess {
    param([string]$FilePath, [string[]]$Arguments = @())
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = $FilePath
    $psi.Arguments = ConvertTo-ArgumentString -Arguments $Arguments
    $psi.UseShellExecute = $false
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $psi.CreateNoWindow = $true
    $proc = [System.Diagnostics.Process]::Start($psi)
    return @{
        Process = $proc
        StdOutTask = $proc.StandardOutput.ReadToEndAsync()
        StdErrTask = $proc.StandardError.ReadToEndAsync()
    }
}

function Get-CapturedResult {
    param($State)
    $proc = $State.Process
    try { $proc.WaitForExit() } catch { }
    $stdout = ''
    $stderr = ''
    try { $stdout = [string]$State.StdOutTask.GetAwaiter().GetResult() } catch { $stdout = '' }
    try { $stderr = [string]$State.StdErrTask.GetAwaiter().GetResult() } catch { $stderr = '' }
    $stdout = $stdout.Trim()
    $stderr = $stderr.Trim()
    $combined = @()
    if ($stdout) { $combined += $stdout }
    if ($stderr) { $combined += $stderr }
    return @{
        ExitCode = $proc.ExitCode
        TimedOut = $false
        StdOut = $stdout
        StdErr = $stderr
        Output = ($combined -join "`n")
    }
}

function Invoke-External {
    param(
        [string]$FilePath,
        [string[]]$Arguments = @(),
        [int]$TimeoutSec = 20
    )
    try {
        $state = Start-CapturedProcess -FilePath $FilePath -Arguments $Arguments
    } catch {
        $msg = $_.Exception.Message
        return @{ ExitCode = -1; TimedOut = $false; StdOut = ''; StdErr = $msg; Output = $msg }
    }
    $proc = $state.Process
    $finished = $false
    try {
        $finished = $proc.WaitForExit($TimeoutSec * 1000)
    } catch {
        $finished = $proc.HasExited
    }
    if (-not $finished) {
        try { $proc.Kill() } catch { }
        $msg = '{0} timed out after {1}s' -f (Split-Path -Leaf $FilePath), $TimeoutSec
        return @{ ExitCode = -1; TimedOut = $true; StdOut = ''; StdErr = $msg; Output = $msg }
    }
    return (Get-CapturedResult -State $state)
}

function Invoke-ProcessWithSpinner {
    param(
        [string]$FilePath,
        [string[]]$Arguments = @(),
        [string]$Label,
        [string]$DoneLabel = '',
        [int]$TimeoutSec = 30,
        [int]$Indent = 2,
        [switch]$Silent
    )
    if (-not $DoneLabel) { $DoneLabel = $Label }
    try {
        $state = Start-CapturedProcess -FilePath $FilePath -Arguments $Arguments
    } catch {
        $msg = $_.Exception.Message
        Write-Host ((' ' * $Indent) + '✗ ') -NoNewline -ForegroundColor 'Red'
        Write-Host ('{0} failed: {1}' -f $Label, $msg) -ForegroundColor 'Red'
        return @{ ExitCode = -1; TimedOut = $false; StdOut = ''; StdErr = $msg; Output = $msg }
    }
    $proc = $state.Process
    $ok = Wait-Spinner -Label $Label -DoneLabel $DoneLabel -TimeoutSec $TimeoutSec -PollMs 150 -Indent $Indent -Silent:$Silent -Condition { $proc.HasExited }
    if (-not $ok) {
        try { if (-not $proc.HasExited) { $proc.Kill() } } catch { }
        $msg = 'timed out after {0}s' -f $TimeoutSec
        return @{ ExitCode = -1; TimedOut = $true; StdOut = ''; StdErr = $msg; Output = $msg }
    }
    return (Get-CapturedResult -State $state)
}

function Test-TcpPort {
    param(
        [string]$HostName = '127.0.0.1',
        [int]$Port = 40000,
        [int]$TimeoutMs = 400
    )
    $client = $null
    try {
        $client = New-Object System.Net.Sockets.TcpClient
        $iar = $client.BeginConnect($HostName, $Port, $null, $null)
        $waited = $iar.AsyncWaitHandle.WaitOne($TimeoutMs, $false)
        if ($waited -and $client.Connected) {
            $client.EndConnect($iar)
            return $true
        }
        return $false
    } catch {
        return $false
    } finally {
        if ($client) { try { $client.Close() } catch { } }
    }
}

# ---------------------------------------------------------------------------
# Discovery: WARP, curl, Python
# ---------------------------------------------------------------------------

function Resolve-WarpCli {
    if ($env:CFW_WARP_CLI) {
        $override = $env:CFW_WARP_CLI.Trim().Trim('"')
        if ($override) {
            if (Test-Path -LiteralPath $override -PathType Leaf) { return (Resolve-Path -LiteralPath $override).Path }
            $foundOverride = Get-Command $override -ErrorAction SilentlyContinue
            if ($foundOverride -and $foundOverride.Source) { return $foundOverride.Source }
        }
        return $null
    }
    $searchPaths = @()
    if ($script:OnWindows) {
        if ($env:ProgramFiles) { $searchPaths += (Join-Path $env:ProgramFiles 'Cloudflare\Cloudflare WARP\warp-cli.exe') }
        if (${env:ProgramFiles(x86)}) { $searchPaths += (Join-Path ${env:ProgramFiles(x86)} 'Cloudflare\Cloudflare WARP\warp-cli.exe') }
        if ($env:LOCALAPPDATA) { $searchPaths += (Join-Path $env:LOCALAPPDATA 'Cloudflare\Cloudflare WARP\warp-cli.exe') }
    } else {
        $searchPaths += @('/usr/bin/warp-cli', '/usr/local/bin/warp-cli', '/opt/homebrew/bin/warp-cli', '/opt/local/bin/warp-cli')
        if ($script:OnMac) { $searchPaths += '/Applications/Cloudflare WARP.app/Contents/Resources/warp-cli' }
    }
    foreach ($p in $searchPaths) {
        if ($p -and (Test-Path -LiteralPath $p -PathType Leaf)) { return $p }
    }
    foreach ($name in @('warp-cli.exe', 'warp-cli')) {
        $cmd = Get-Command $name -ErrorAction SilentlyContinue
        if ($cmd -and $cmd.Source) { return $cmd.Source }
    }
    return $null
}

function Resolve-Tor {
    $envTor = $env:CFW_TOR
    if (-not $envTor) {
        try {
            $regTor = (Get-ItemProperty -Path 'HKCU:\Environment' -Name 'CFW_TOR' -ErrorAction Stop).CFW_TOR
            if ($regTor) { $envTor = $regTor }
        } catch { }
    }
    if ($envTor) {
        $override = $envTor.Trim().Trim('"')
        if ($override) {
            if (Test-Path -LiteralPath $override -PathType Leaf) { return (Resolve-Path -LiteralPath $override).Path }
            $foundOverride = Get-Command $override -ErrorAction SilentlyContinue
            if ($foundOverride -and $foundOverride.Source) { return $foundOverride.Source }
        }
        return $null
    }
    $searchPaths = @()
    if ($script:OnWindows) {
        foreach ($base in @($env:ProgramFiles, ${env:ProgramFiles(x86)}, $env:LOCALAPPDATA, $env:USERPROFILE)) {
            if (-not $base) { continue }
            $searchPaths += (Join-Path $base 'Tor Browser\Browser\TorBrowser\Tor\tor.exe')
            $searchPaths += (Join-Path $base 'Tor Bundle\Browser\TorBrowser\Tor\tor.exe')
        }
        $searchPaths += @('C:\Tor\tor.exe')
    } else {
        $searchPaths += @('/usr/bin/tor', '/usr/local/bin/tor', '/opt/homebrew/bin/tor', '/opt/local/bin/tor', '/usr/sbin/tor')
    }
    foreach ($p in $searchPaths) {
        if ($p -and (Test-Path -LiteralPath $p -PathType Leaf)) { return (Resolve-Path -LiteralPath $p).Path }
    }
    foreach ($name in @('tor.exe', 'tor')) {
        if ($script:OnWindows -and $name -eq 'tor') { continue }
        $cmd = Get-Command $name -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
        if ($cmd -and $cmd.Source) { return $cmd.Source }
    }
    return $null
}

function Get-TorVersion {
    param([string]$TorPath)
    $res = Invoke-External -FilePath $TorPath -Arguments @('--version') -TimeoutSec 8
    if ($res.StdOut) {
        $lines = @($res.StdOut -split "\r?\n" | Where-Object { $_.Trim() } | Select-Object -First 1)
        if ($lines.Count -gt 0) {
            $first = $lines[0].Trim()
            if ($first.Length -gt 60) { $first = $first.Substring(0, 60) }
            return $first
        }
    }
    return 'unknown'
}

function Resolve-OpenCode {
    foreach ($name in @('opencode', 'opencode.exe', 'opencode.cmd', 'opencode.ps1')) {
        $command = Get-Command -Name $name -CommandType Application,ExternalScript -ErrorAction SilentlyContinue | Select-Object -First 1
        if (-not $command) { continue }
        if ($command.Path) { return $command.Path }
        if ($command.Source) { return $command.Source }
    }
    return $null
}

function Resolve-Curl {
    if ($script:OnWindows) {
        $cmd = Get-Command 'curl.exe' -ErrorAction SilentlyContinue
        if ($cmd -and $cmd.Source) { return $cmd.Source }
        if ($env:SystemRoot) {
            $sys = Join-Path $env:SystemRoot 'System32\curl.exe'
            if (Test-Path -LiteralPath $sys -PathType Leaf) { return $sys }
        }
    } else {
        $cmd = Get-Command 'curl' -ErrorAction SilentlyContinue
        if ($cmd -and $cmd.Source) { return $cmd.Source }
        foreach ($path in @('/usr/bin/curl', '/usr/local/bin/curl')) {
            if (Test-Path -LiteralPath $path -PathType Leaf) { return $path }
        }
    }
    return $null
}

function Find-Python {
    if ($script:OnWindows) {
        $names = @('python3.exe', 'python.exe', 'py.exe')
    } else {
        $names = @('python3', 'python', 'py')
    }
    foreach ($name in $names) {
        $cmd = Get-Command $name -ErrorAction SilentlyContinue
        if ($cmd -and $cmd.Source -and (-not $script:OnWindows -or $cmd.Source -notmatch 'WindowsApps')) {
            return $cmd.Source
        }
    }
    $candidates = @()
    if ($script:OnWindows) {
        $roots = @()
        if ($env:LOCALAPPDATA) { $roots += (Join-Path $env:LOCALAPPDATA 'Programs\Python') }
        if ($env:ProgramFiles) { $roots += $env:ProgramFiles }
        $roots += 'C:\'
        foreach ($root in $roots) {
            if (-not (Test-Path -LiteralPath $root -PathType Container)) { continue }
            $dirs = @(Get-ChildItem -LiteralPath $root -Directory -Filter 'Python*' -ErrorAction SilentlyContinue)
            foreach ($dir in $dirs) {
                $exe = Join-Path $dir.FullName 'python.exe'
                if (-not (Test-Path -LiteralPath $exe -PathType Leaf)) { continue }
                $version = 0
                if ($dir.Name -match '^Python(\d+)') { $version = [int]$Matches[1] }
                $candidates += [pscustomobject]@{ Path = $exe; Version = $version }
            }
        }
        if ($candidates.Count -gt 0) {
            $best = @($candidates | Sort-Object -Property Version -Descending | Select-Object -First 1)
            if ($best.Count -gt 0) { return $best[0].Path }
        }
    } else {
        foreach ($path in @('/usr/bin/python3', '/usr/local/bin/python3', '/opt/homebrew/bin/python3', '/opt/local/bin/python3', (Join-Path $HOME '.local/bin/python3'))) {
            if (Test-Path -LiteralPath $path -PathType Leaf) { return $path }
        }
    }
    return $null
}

# ---------------------------------------------------------------------------
# Prefs
# ---------------------------------------------------------------------------

function Load-Prefs {
    $result = @{ enabled = $false; port = [int]$script:Config.port }
    if (Test-Path -LiteralPath $PrefsFile) {
        try {
            $raw = Get-Content -LiteralPath $PrefsFile -Raw
            if ($raw -and $raw.Trim()) {
                $loaded = $raw | ConvertFrom-Json
                if ($null -ne $loaded) {
                    foreach ($prop in $loaded.PSObject.Properties) { $result[$prop.Name] = $prop.Value }
                }
            }
        } catch { }
    }
    return $result
}

function Save-Prefs {
    param($Prefs)
    if (-not (Test-Path -LiteralPath $DataDir)) {
        $null = New-Item -ItemType Directory -Path $DataDir -Force
    }
    $Prefs | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $PrefsFile -Encoding UTF8
}

function Get-TorPrefs {
    param($Prefs)
    $tor = [ordered]@{
        enabled = $false
        socksPort = 0
        port = 0
        controlPort = 0
        managed = $false
        pid = 0
    }
    if ($null -eq $Prefs) { return $tor }
    $raw = $null
    if ($Prefs -is [System.Collections.IDictionary]) {
        if ($Prefs.Contains('tor')) { $raw = $Prefs['tor'] }
    } elseif ($null -ne $Prefs.PSObject.Properties['tor']) {
        $raw = $Prefs.PSObject.Properties['tor'].Value
    }
    if ($null -eq $raw) { return $tor }
    $readTorField = {
        param([string]$FieldName)
        if ($raw -is [System.Collections.IDictionary]) {
            if ($raw.Contains($FieldName)) { return $raw[$FieldName] }
        } else {
            $prop = $raw.PSObject.Properties[$FieldName]
            if ($null -ne $prop) { return $prop.Value }
        }
        return $null
    }
    $v = & $readTorField 'enabled'
    if ($null -ne $v) { $tor.enabled = [bool]$v }
    $v = & $readTorField 'managed'
    if ($null -ne $v) { $tor.managed = [bool]$v }
    $parsed = 0
    $v = & $readTorField 'pid'
    if ($null -ne $v -and [int]::TryParse([string]$v, [ref]$parsed) -and $parsed -gt 0) { $tor.pid = $parsed }
    $v = & $readTorField 'socksPort'
    if ($null -ne $v -and [int]::TryParse([string]$v, [ref]$parsed) -and $parsed -gt 0 -and $parsed -le 65535) { $tor.socksPort = $parsed }
    $v = & $readTorField 'port'
    if ($null -ne $v -and [int]::TryParse([string]$v, [ref]$parsed) -and $parsed -gt 0 -and $parsed -le 65535) { $tor.port = $parsed }
    $v = & $readTorField 'controlPort'
    if ($null -ne $v -and [int]::TryParse([string]$v, [ref]$parsed) -and $parsed -gt 0 -and $parsed -le 65535) { $tor.controlPort = $parsed }
    if ($tor.socksPort -eq 0 -and $tor.port -gt 0) { $tor.socksPort = $tor.port }
    if ($tor.port -eq 0 -and $tor.socksPort -gt 0) { $tor.port = $tor.socksPort }
    return $tor
}

function Get-TorPorts {
    param($Prefs)
    $saved = Get-TorPrefs -Prefs $Prefs
    $socks = 9050
    $control = 9051
    if ($saved.socksPort -gt 0) { $socks = [int]$saved.socksPort }
    if ($saved.controlPort -gt 0) { $control = [int]$saved.controlPort }
    if ($script:ConfigExplicit.ContainsKey('torSocksPort')) { $socks = [int]$script:Config.torSocksPort }
    if ($script:ConfigExplicit.ContainsKey('torControlPort')) { $control = [int]$script:Config.torControlPort }
    $warpPorts = @()
    if ($script:Config.Contains('port')) { $warpPorts += [int]$script:Config.port }
    if ($null -ne $Prefs) {
        $rawPrefsPort = $null
        if ($Prefs -is [System.Collections.IDictionary]) {
            if ($Prefs.Contains('port')) { $rawPrefsPort = $Prefs['port'] }
        } elseif ($null -ne $Prefs.PSObject.Properties['port']) {
            $rawPrefsPort = $Prefs.PSObject.Properties['port'].Value
        }
        $parsedPrefsPort = 0
        if ($null -ne $rawPrefsPort -and [int]::TryParse([string]$rawPrefsPort, [ref]$parsedPrefsPort) -and $parsedPrefsPort -gt 0 -and $parsedPrefsPort -le 65535) {
            $warpPorts += $parsedPrefsPort
        }
    }
    if ($socks -eq $control) {
        throw ('Tor SOCKS port {0} collides with the Tor control port {1}.' -f $socks, $control)
    }
    foreach ($warpPort in @($warpPorts | Select-Object -Unique)) {
        if ($socks -eq $warpPort) { throw ('Tor SOCKS port {0} collides with the WARP proxy port {1}.' -f $socks, $warpPort) }
        if ($control -eq $warpPort) { throw ('Tor control port {0} collides with the WARP proxy port {1}.' -f $control, $warpPort) }
    }
    return @{ SocksPort = $socks; ControlPort = $control; Saved = $saved }
}

function Save-TorPrefs {
    param($Prefs, [hashtable]$Values)
    $current = Get-TorPrefs -Prefs $Prefs
    foreach ($name in $Values.Keys) { $current[$name] = $Values[$name] }
    $current.port = [int]$current.socksPort
    $Prefs['tor'] = [ordered]@{
        enabled = [bool]$current.enabled
        port = [int]$current.port
        socksPort = [int]$current.socksPort
        controlPort = [int]$current.controlPort
        managed = [bool]$current.managed
        pid = [int]$current.pid
    }
}

# ---------------------------------------------------------------------------
# WARP state helpers
# ---------------------------------------------------------------------------

function ConvertTo-WarpState {
    param([string]$Text)
    if (-not $Text) { return 'Unknown' }
    if ($Text -match '(?i)\bdisconnected\b') { return 'Disconnected' }
    if ($Text -match '(?i)\bdisconnecting\b') { return 'Disconnecting' }
    if ($Text -match '(?i)\bconnecting\b') { return 'Connecting' }
    if ($Text -match '(?i)\bconnected\b') { return 'Connected' }
    if ($Text -match '(?i)missing registration|not registered|no registration') { return 'Not registered' }
    return 'Unknown'
}

function Get-StateDisplay {
    param([string]$State)
    switch ($State) {
        'Connected' { return @{ Glyph = '●'; Color = 'Green' } }
        'Disconnected' { return @{ Glyph = '○'; Color = 'Red' } }
        'Connecting' { return @{ Glyph = '◐'; Color = 'Yellow' } }
        'Disconnecting' { return @{ Glyph = '◐'; Color = 'Yellow' } }
        default { return @{ Glyph = '○'; Color = 'Yellow' } }
    }
}

function Get-WarpState {
    param([string]$WarpCli)
    $res = Invoke-External -FilePath $WarpCli -Arguments @('status') -TimeoutSec 10
    return (ConvertTo-WarpState -Text $res.Output)
}

function Get-WarpRegistration {
    param([string]$WarpCli)
    $res = Invoke-External -FilePath $WarpCli -Arguments @('registration', 'show') -TimeoutSec 10
    $raw = $res.Output
    $missing = ($res.ExitCode -ne 0) -or ($raw -match '(?i)not registered|no registration|missing registration')
    return @{ Ok = (-not $missing); Raw = $raw; ExitCode = $res.ExitCode }
}

function Invoke-WarpRun {
    param(
        [string]$WarpCli,
        [string[]]$Arguments,
        [string]$Label,
        [switch]$ShowProgress,
        [int]$Indent = 2,
        [int]$TimeoutSec = 20
    )
    if ($ShowProgress) {
        return (Invoke-ProcessWithSpinner -FilePath $WarpCli -Arguments $Arguments -Label $Label -DoneLabel $Label -TimeoutSec $TimeoutSec -Indent $Indent -Silent)
    }
    return (Invoke-External -FilePath $WarpCli -Arguments $Arguments -TimeoutSec $TimeoutSec)
}

function Get-EgressProbe {
    param(
        [int]$Port = 0,
        [switch]$Tor,
        [switch]$Silent,
        [int]$Indent = 2
    )
    if ($Port -le 0) { $Port = [int]$script:Config.port }
    $viaName = 'WARP'
    $viaId = 'warp'
    if ($Tor) { $viaName = 'Tor'; $viaId = 'tor' }
    $curl = Resolve-Curl
    if (-not $curl) {
        if (-not $Silent) { Write-Step -Kind 'warn' -Text 'curl.exe not found; egress probe skipped' -Indent $Indent }
        return @{ Ok = $false; Ip = ''; Warp = ''; Error = 'curl.exe not found'; Raw = ''; Via = $viaId }
    }
    $timeout = [int]$script:Config.timeoutSeconds
    $curlArgs = @('-s', '--max-time', [string]$timeout, '--connect-timeout', '3', '--socks5-hostname', "127.0.0.1:$Port", [string]$script:Config.probeUrl)
    $res = Invoke-ProcessWithSpinner -FilePath $curl -Arguments $curlArgs -Label ('Probing egress IP through {0}' -f $viaName) -DoneLabel ('{0} egress probe' -f $viaName) -TimeoutSec ($timeout + 4) -Indent $Indent -Silent
    $ip = ''
    $warp = ''
    foreach ($line in ($res.StdOut -split "\r?\n")) {
        $t = $line.Trim()
        if ($t -match '^ip=(.+)$') { $ip = $Matches[1].Trim() }
        elseif ($t -match '^warp=(.+)$') { $warp = $Matches[1].Trim() }
    }
    $ok = ($res.ExitCode -eq 0 -and $ip)
    $err = ''
    if (-not $ok) {
        if ($res.Output) { $err = $res.Output }
        elseif ($res.StdErr) { $err = $res.StdErr }
        else { $err = 'egress probe returned no IP' }
    }
    if (-not $Silent) {
        if ($ok) {
            $warpLabel = ''
            if ($warp) { $warpLabel = ' (warp {0})' -f $warp }
            if ($Tor) {
                Write-Step -Kind 'ok' -Text ('Tor egress IP {0}{1}' -f $ip, $warpLabel) -Indent $Indent
            } else {
                Write-Step -Kind 'ok' -Text ('Egress IP {0}{1}' -f $ip, $warpLabel) -Indent $Indent
            }
        } else {
            if ($Tor) {
                Write-Step -Kind 'warn' -Text 'Tor egress probe failed' -Detail $err -Indent $Indent
            } else {
                Write-Step -Kind 'warn' -Text 'Egress probe failed' -Detail $err -Indent $Indent
            }
        }
    }
    return @{ Ok = [bool]$ok; Ip = $ip; Warp = $warp; Error = $err; Raw = $res.StdOut; Via = $viaId }
}

function Connect-WarpProxy {
    param(
        [string]$WarpCli,
        [int]$Port = 40000,
        [switch]$ShowProgress,
        [int]$Indent = 2
    )
    # 1. Registration
    $reg = Get-WarpRegistration -WarpCli $WarpCli
    if (-not $reg.Ok) {
        $r = Invoke-WarpRun -WarpCli $WarpCli -Arguments @('registration', 'new') -Label 'Creating WARP registration' -ShowProgress:$ShowProgress -Indent $Indent -TimeoutSec 25
        if ($r.ExitCode -ne 0) {
            if ($ShowProgress) { Write-Step -Kind 'fail' -Text 'Could not create WARP registration' -Detail $r.Output -Indent $Indent }
            return $false
        }
        if ($ShowProgress) { Write-Step -Kind 'ok' -Text 'WARP registration created' -Indent $Indent }
        $reg = Get-WarpRegistration -WarpCli $WarpCli
        if (-not $reg.Ok) {
            if ($ShowProgress) { Write-Step -Kind 'fail' -Text 'WARP registration is still missing' -Detail $reg.Raw -Indent $Indent }
            return $false
        }
    } elseif ($ShowProgress) {
        Write-Step -Kind 'ok' -Text 'WARP registration ready' -Indent $Indent
    }

    # 2. Proxy mode (retry once after registration if warp-cli asks for it)
    $r = Invoke-WarpRun -WarpCli $WarpCli -Arguments @('mode', 'proxy') -Label 'Switching WARP to proxy mode' -ShowProgress:$ShowProgress -Indent $Indent
    if ($r.ExitCode -ne 0 -and $r.Output -match '(?i)missing registration') {
        $null = Invoke-External -FilePath $WarpCli -Arguments @('registration', 'new') -TimeoutSec 25
        $r = Invoke-WarpRun -WarpCli $WarpCli -Arguments @('mode', 'proxy') -Label 'Switching WARP to proxy mode after registration' -ShowProgress:$ShowProgress -Indent $Indent
    }
    if ($r.ExitCode -ne 0) {
        if ($ShowProgress) { Write-Step -Kind 'fail' -Text 'Could not switch WARP to proxy mode' -Detail $r.Output -Indent $Indent }
        return $false
    }
    if ($ShowProgress) { Write-Step -Kind 'ok' -Text 'Proxy mode enabled' -Indent $Indent }

    # 3. Proxy port
    $r = Invoke-WarpRun -WarpCli $WarpCli -Arguments @('proxy', 'port', [string]$Port) -Label ('Setting proxy port to {0}' -f $Port) -ShowProgress:$ShowProgress -Indent $Indent
    if ($r.ExitCode -ne 0) {
        if ($ShowProgress) { Write-Step -Kind 'fail' -Text ('Could not set proxy port to {0}' -f $Port) -Detail $r.Output -Indent $Indent }
        return $false
    }
    if ($ShowProgress) { Write-Step -Kind 'ok' -Text ('Proxy port set to {0}' -f $Port) -Indent $Indent }

    # 4. Connect
    $r = Invoke-WarpRun -WarpCli $WarpCli -Arguments @('connect') -Label 'Requesting WARP connection' -ShowProgress:$ShowProgress -Indent $Indent
    if ($r.ExitCode -ne 0) {
        if ($ShowProgress) { Write-Step -Kind 'fail' -Text 'WARP connect command failed' -Detail $r.Output -Indent $Indent }
        return $false
    }
    if ($ShowProgress) { Write-Step -Kind 'ok' -Text 'Connect request accepted' -Indent $Indent }

    # 5. Wait for Connected
    $connected = Wait-Spinner -Label 'Waiting for WARP to connect' -DoneLabel 'Connected to WARP' -TimeoutSec 30 -PollMs 500 -Indent $Indent -Silent:(-not $ShowProgress) -Condition { (Get-WarpState -WarpCli $WarpCli) -eq 'Connected' }
    if (-not $connected) { return $false }
    return $true
}

# ---------------------------------------------------------------------------
# Tor helpers: managed daemon, control port, state
# ---------------------------------------------------------------------------

function Test-TorProcess {
    param([int]$ProcessId)
    if ($ProcessId -le 0) { return $false }
    try {
        $proc = Get-Process -Id $ProcessId -ErrorAction Stop
        if ($null -eq $proc) { return $false }
        return ([string]$proc.ProcessName -match '^(?i)tor$')
    } catch {
        return $false
    }
}

function Get-TorLogTail {
    foreach ($logPath in @($TorDaemonLog, $TorErrorLog, $TorStdoutLog)) {
        if (-not (Test-Path -LiteralPath $logPath -PathType Leaf)) { continue }
        try {
            $lines = @(Get-Content -LiteralPath $logPath -Tail 5 -ErrorAction SilentlyContinue | Where-Object { $_.Trim() })
            if ($lines.Count -gt 0) {
                $last = $lines[$lines.Count - 1].Trim()
                if ($last.Length -gt 140) { $last = $last.Substring($last.Length - 140) }
                return $last
            }
        } catch { }
    }
    return ''
}

function Write-TorAttemptLog {
    param([string]$Message)
    try {
        if (-not (Test-Path -LiteralPath $DataDir -PathType Container)) { $null = New-Item -ItemType Directory -Path $DataDir -Force }
        $stamp = (Get-Date).ToString('yyyy-MM-dd HH:mm:ss')
        Add-Content -LiteralPath $TorAttemptLog -Value ('[{0}] {1}' -f $stamp, $Message) -Encoding UTF8
    } catch { }
}

function Write-TorConfig {
    param([int]$SocksPort, [int]$ControlPort)
    if (-not (Test-Path -LiteralPath $TorDir -PathType Container)) { $null = New-Item -ItemType Directory -Path $TorDir -Force }
    if (-not (Test-Path -LiteralPath $TorDataDir -PathType Container)) { $null = New-Item -ItemType Directory -Path $TorDataDir -Force }
    $dataPath = ($TorDataDir -replace '\\', '/')
    $logPath = ($TorDaemonLog -replace '\\', '/')
    $lines = @(
        ('SocksPort 127.0.0.1:{0}' -f $SocksPort)
        ('ControlPort 127.0.0.1:{0}' -f $ControlPort)
        'CookieAuthentication 1'
        'ClientOnly 1'
        ('DataDirectory "{0}"' -f $dataPath)
    )
    [System.IO.File]::WriteAllLines($TorRcFile, [string[]]$lines, (New-Object System.Text.UTF8Encoding($false)))
}

function Start-TorManaged {
    param([string]$TorPath, [int]$SocksPort, [int]$ControlPort)
    Write-TorConfig -SocksPort $SocksPort -ControlPort $ControlPort
    $argumentText = ConvertTo-ArgumentString -Arguments @('-f', $TorRcFile)
    $startParams = @{
        FilePath = $TorPath
        ArgumentList = $argumentText
        WorkingDirectory = $TorDir
        PassThru = $true
        ErrorAction = 'Stop'
    }
    if ($script:OnWindows) {
        # Hidden ShellExecute launch without stream redirection keeps a detached tor from
        # inheriting the caller's stdout pipe handle in Windows PowerShell 5.1, which would
        # otherwise hold piped cfw output open until tor exits. Tor writes its own tor.log.
        $startParams.WindowStyle = 'Hidden'
    } else {
        $startParams.RedirectStandardOutput = $TorStdoutLog
        $startParams.RedirectStandardError = $TorErrorLog
    }
    try {
        $proc = Start-Process @startParams
    } catch {
        throw ('could not start tor: ' + $_.Exception.Message)
    }
    if ($null -eq $proc) { throw 'tor process did not start' }
    return [int]$proc.Id
}

function Stop-TorProcess {
    param([int]$ProcessId, [int]$TimeoutSec = 6)
    if (-not (Test-TorProcess -ProcessId $ProcessId)) { return $true }
    try { Stop-Process -Id $ProcessId -Force -ErrorAction Stop } catch { return $false }
    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    while ($sw.Elapsed.TotalSeconds -lt $TimeoutSec) {
        if (-not (Test-TorProcess -ProcessId $ProcessId)) { return $true }
        Start-Sleep -Milliseconds 150
    }
    return (-not (Test-TorProcess -ProcessId $ProcessId))
}

function Set-TorPrefsInactive {
    param([int]$SocksPort = 0, [int]$ControlPort = 0)
    try {
        $prefsNow = Load-Prefs
        $values = @{ enabled = $false; managed = $false; pid = 0 }
        if ($SocksPort -gt 0) { $values.socksPort = $SocksPort; $values.port = $SocksPort }
        if ($ControlPort -gt 0) { $values.controlPort = $ControlPort }
        Save-TorPrefs -Prefs $prefsNow -Values $values
        Save-Prefs -Prefs $prefsNow
    } catch { }
}

function Restart-TorManaged {
    param(
        [int]$OldProcessId,
        [string]$TorPath,
        [int]$SocksPort,
        [int]$ControlPort,
        [int]$WaitSec = 45
    )
    if ($OldProcessId -gt 0 -and (Test-TorProcess -ProcessId $OldProcessId)) {
        if (-not (Stop-TorProcess -ProcessId $OldProcessId -TimeoutSec 6)) {
            return @{ Ok = $false; ProcessId = 0; Error = 'could not stop the existing Tor process' }
        }
    }
    $newId = 0
    try {
        $newId = Start-TorManaged -TorPath $TorPath -SocksPort $SocksPort -ControlPort $ControlPort
    } catch {
        Set-TorPrefsInactive -SocksPort $SocksPort -ControlPort $ControlPort
        return @{ Ok = $false; ProcessId = 0; Error = $_.Exception.Message }
    }
    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    while ($sw.Elapsed.TotalSeconds -lt $WaitSec) {
        if (Test-TcpPort -HostName '127.0.0.1' -Port $SocksPort -TimeoutMs 300) {
            return @{ Ok = $true; ProcessId = $newId; Error = '' }
        }
        if (-not (Test-TorProcess -ProcessId $newId)) {
            $tail = Get-TorLogTail
            if (-not $tail) { $tail = 'tor process exited during startup' }
            Set-TorPrefsInactive -SocksPort $SocksPort -ControlPort $ControlPort
            return @{ Ok = $false; ProcessId = 0; Error = $tail }
        }
        Start-Sleep -Milliseconds 400
    }
    $reason = 'timed out after {0}s waiting for the Tor SOCKS listener' -f $WaitSec
    $tail = Get-TorLogTail
    if ($tail) { $reason = $reason + ': ' + $tail }
    $null = Stop-TorProcess -ProcessId $newId -TimeoutSec 4
    Set-TorPrefsInactive -SocksPort $SocksPort -ControlPort $ControlPort
    return @{ Ok = $false; ProcessId = 0; Error = $reason }
}

function Get-TorState {
    param([int]$SocksPort = 9050, [int]$ControlPort = 9051)
    $socksUp = $false
    $controlUp = $false
    if ($SocksPort -gt 0) { $socksUp = Test-TcpPort -HostName '127.0.0.1' -Port $SocksPort -TimeoutMs 350 }
    if ($ControlPort -gt 0) { $controlUp = Test-TcpPort -HostName '127.0.0.1' -Port $ControlPort -TimeoutMs 250 }
    # A control-only listener cannot carry egress; Tor counts as running only when SOCKS5 is listening.
    return @{ Running = [bool]$socksUp; SocksListening = $socksUp; ControlListening = $controlUp }
}

function Read-TorControlReply {
    param($Reader)
    $lines = @()
    for ($i = 0; $i -lt 60; $i++) {
        $line = $null
        try { $line = $Reader.ReadLine() } catch { return @{ Code = ''; Text = $_.Exception.Message } }
        if ($null -eq $line) { break }
        $lines += $line
        if ($line -match '^\d{3} ') { break }
    }
    $code = ''
    if ($lines.Count -gt 0 -and $lines[$lines.Count - 1] -match '^(\d{3}) ') { $code = $Matches[1] }
    return @{ Code = $code; Text = ($lines -join ' | ') }
}

function Get-TorCookieCandidates {
    $paths = @()
    if ($env:CFW_TOR_COOKIE_FILE) { $paths += $env:CFW_TOR_COOKIE_FILE.Trim().Trim('"') }
    $paths += (Join-Path $TorDataDir 'control_auth_cookie')
    if (-not $script:OnWindows) {
        $paths += @('/run/tor/control_auth_cookie', '/var/run/tor/control_auth_cookie', '/usr/local/var/run/tor/control_auth_cookie', '/opt/homebrew/var/run/tor/control_auth_cookie', '/opt/local/var/run/tor/control_auth_cookie')
    }
    return $paths
}

function Send-TorNewNym {
    param([int]$ControlPort = 9051, [int]$TimeoutMs = 3000)
    $authCandidates = @()
    foreach ($cookiePath in @(Get-TorCookieCandidates)) {
        if (-not $cookiePath) { continue }
        if (Test-Path -LiteralPath $cookiePath -PathType Leaf) {
            try {
                $bytes = [System.IO.File]::ReadAllBytes($cookiePath)
                if ($bytes.Length -gt 0) {
                    $hex = ([System.BitConverter]::ToString($bytes) -replace '-', '').ToLowerInvariant()
                    if ($authCandidates -notcontains $hex) { $authCandidates += $hex }
                }
            } catch { }
        }
    }
    # Keep trying every existing cookie file before falling back to a null-password connection.
    if ($authCandidates -notcontains '') { $authCandidates += '' }
    $lastError = 'control port did not accept authentication'
    foreach ($auth in $authCandidates) {
        $client = $null
        try {
            $client = New-Object System.Net.Sockets.TcpClient
            $iar = $client.BeginConnect('127.0.0.1', $ControlPort, $null, $null)
            if (-not $iar.AsyncWaitHandle.WaitOne($TimeoutMs, $false)) {
                $lastError = 'control port connect timed out'
                continue
            }
            $client.EndConnect($iar)
            $client.ReceiveTimeout = $TimeoutMs
            $client.SendTimeout = $TimeoutMs
            $stream = $client.GetStream()
            $writer = New-Object System.IO.StreamWriter($stream, (New-Object System.Text.UTF8Encoding($false)))
            $writer.AutoFlush = $true
            $writer.NewLine = "`r`n"
            $reader = New-Object System.IO.StreamReader($stream, [System.Text.Encoding]::ASCII)
            $authCommand = 'AUTHENTICATE'
            if ($auth) { $authCommand = 'AUTHENTICATE ' + $auth }
            $writer.WriteLine($authCommand)
            $reply = Read-TorControlReply -Reader $reader
            if ($reply.Code -ne '250') {
                $lastError = 'authentication failed: ' + $reply.Text
                continue
            }
            $writer.WriteLine('SIGNAL NEWNYM')
            $reply = Read-TorControlReply -Reader $reader
            if ($reply.Code -eq '250') {
                try { $writer.WriteLine('QUIT') } catch { }
                return @{ Ok = $true; Error = '' }
            }
            $lastError = 'SIGNAL NEWNYM failed: ' + $reply.Text
        } catch {
            $lastError = $_.Exception.Message
        } finally {
            if ($client) { try { $client.Close() } catch { } }
        }
    }
    return @{ Ok = $false; Error = $lastError }
}

function Write-TorMissing {
    param([string]$Message = 'tor was not found on this machine.')
    $rows = @(
        '',
        @(
            @{ Text = '  ✗ '; Color = 'Red' },
            @{ Text = $Message; Color = 'Red' }
        ),
        '',
        @{ Text = '  Install Tor with:'; Color = 'Gray' }
    )
    foreach ($command in (Get-TorInstallCommands)) {
        $rows += ,@(@{ Text = ('    ' + $command); Color = 'Cyan' })
    }
    $rows += ,@(@{ Text = '  Download: https://www.torproject.org/download/'; Color = 'Cyan' })
    $rows += ''
    $rows += ,@(
        @{ Text = '  Then re-run: '; Color = 'DarkGray' },
        @{ Text = 'cfw tor status'; Color = 'White' }
    )
    $rows += ''
    Write-Box -Title 'Tor not found' -BorderColor 'Red' -TitleColor 'Red' -Rows $rows
    Write-Host ''
}

# ---------------------------------------------------------------------------
# Free identity purge (auth.json + opencode.db via Python)
# ---------------------------------------------------------------------------

function Invoke-FreeIdentityPurge {
    $result = @{
        AuthStatus = 'absent'
        AuthBackup = ''
        AuthError = ''
        DbStatus = 'absent'
        DbBackup = ''
        Credentials = 0
        Accounts = 0
        ControlAccounts = 0
        BackedUpRows = 0
        DbError = ''
    }

    # auth.json: remove the opencode entry, keep a timestamped backup
    if (Test-Path -LiteralPath $AuthFile) {
        try {
            $raw = Get-Content -LiteralPath $AuthFile -Raw
            $auth = $null
            if ($raw -and $raw.Trim()) { $auth = $raw | ConvertFrom-Json }
            if ($null -ne $auth -and ($auth.PSObject.Properties.Name -contains 'opencode')) {
                if (-not (Test-Path -LiteralPath $BackupDir)) {
                    $null = New-Item -ItemType Directory -Path $BackupDir -Force
                }
                $stamp = Get-Date -Format 'yyyyMMddHHmmss'
                $authBackupPath = Join-Path $BackupDir ('auth.json.{0}.bak' -f $stamp)
                Copy-Item -LiteralPath $AuthFile -Destination $authBackupPath -Force
                $auth.PSObject.Properties.Remove('opencode')
                $auth | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $AuthFile -Encoding UTF8
                $result.AuthStatus = 'removed'
                $result.AuthBackup = $authBackupPath
            } else {
                $result.AuthStatus = 'no-entry'
            }
        } catch {
            $result.AuthStatus = 'failed'
            $result.AuthError = $_.Exception.Message
        }
    }

    # opencode.db: dump and delete free identity rows via Python sqlite3
    if (Test-Path -LiteralPath $DbFile) {
        $python = Find-Python
        if (-not $python) {
            $result.DbStatus = 'no-python'
            $result.DbError = 'Python was not found (looked for python, python3, and py on PATH and common install folders)'
        } else {
            $py = @'
import json
import os
import sqlite3
import sys
import time

db_path = sys.argv[1]
backup_dir = sys.argv[2]
stamp = int(time.time())

conn = sqlite3.connect(db_path, timeout=15)
conn.row_factory = sqlite3.Row
cur = conn.cursor()


def dump(sql, cols):
    try:
        cur.execute(sql)
        return [dict(zip(cols, [row[i] for i in range(len(cols))])) for row in cur.fetchall()]
    except sqlite3.Error:
        return []


def delete_rows(sql):
    try:
        cur.execute(sql)
        return max(cur.rowcount, 0)
    except sqlite3.Error:
        return 0


cred = dump("SELECT id, integration_id, label, value, connector_id, method_id, active, time_created, time_updated FROM credential WHERE integration_id = 'opencode'", ["id", "integration_id", "label", "value", "connector_id", "method_id", "active", "time_created", "time_updated"])
acct = dump("SELECT id, email, url, access_token, refresh_token, token_expiry, time_created, time_updated FROM account WHERE url LIKE '%opencode.ai%'", ["id", "email", "url", "access_token", "refresh_token", "token_expiry", "time_created", "time_updated"])
ctrl = dump("SELECT email, url, access_token, refresh_token, token_expiry, active, time_created, time_updated FROM control_account WHERE url LIKE '%opencode.ai%'", ["email", "url", "access_token", "refresh_token", "token_expiry", "active", "time_created", "time_updated"])

backup_name = None
deleted_cred = 0
deleted_acct = 0
deleted_ctrl = 0

if cred or acct or ctrl:
    os.makedirs(backup_dir, exist_ok=True)
    backup = {"credential": cred, "account": acct, "control_account": ctrl}
    backup_name = "free-identity-{0}.json".format(stamp)
    with open(os.path.join(backup_dir, backup_name), "w", encoding="utf-8") as handle:
        json.dump(backup, handle)
    deleted_cred = delete_rows("DELETE FROM credential WHERE integration_id = 'opencode'")
    deleted_acct = delete_rows("DELETE FROM account WHERE url LIKE '%opencode.ai%'")
    deleted_ctrl = delete_rows("DELETE FROM control_account WHERE url LIKE '%opencode.ai%'")
    try:
        cur.execute("UPDATE account_state SET active_account_id = NULL, active_org_id = NULL")
    except sqlite3.Error:
        pass
    conn.commit()
    try:
        conn.execute("PRAGMA wal_checkpoint(TRUNCATE);")
    except sqlite3.Error:
        pass

conn.close()
print(json.dumps({
    "credentials": deleted_cred,
    "accounts": deleted_acct,
    "control_accounts": deleted_ctrl,
    "backed_up": len(cred) + len(acct) + len(ctrl),
    "backup": backup_name,
}))
'@
            $tmpPy = Join-Path ([System.IO.Path]::GetTempPath()) ('CFW_purge_{0}.py' -f [Guid]::NewGuid().ToString('N'))
            try {
                Set-Content -LiteralPath $tmpPy -Value $py -Encoding ASCII
                $res = Invoke-ProcessWithSpinner -FilePath $python -Arguments @($tmpPy, $DbFile, $BackupDir) -Label 'Purging free identity rows from opencode.db' -DoneLabel 'opencode.db purge' -TimeoutSec 60 -Silent
                if ($res.ExitCode -ne 0) {
                    $result.DbStatus = 'failed'
                    $result.DbError = $res.Output
                } else {
                    $lines = @($res.StdOut -split "\r?\n" | Where-Object { $_.Trim() } | Select-Object -Last 1)
                    $parsed = $null
                    if ($lines.Count -gt 0) {
                        try { $parsed = $lines[0] | ConvertFrom-Json } catch { $parsed = $null }
                    }
                    if ($null -eq $parsed) {
                        $result.DbStatus = 'failed'
                        $result.DbError = 'Could not parse Python purge output'
                    } else {
                        $result.Credentials = [int]$parsed.credentials
                        $result.Accounts = [int]$parsed.accounts
                        $result.ControlAccounts = [int]$parsed.control_accounts
                        $result.BackedUpRows = [int]$parsed.backed_up
                        if ($parsed.backup) { $result.DbBackup = Join-Path $BackupDir ([string]$parsed.backup) }
                        if (($result.Credentials + $result.Accounts + $result.ControlAccounts) -gt 0) {
                            $result.DbStatus = 'purged'
                        } else {
                            $result.DbStatus = 'no-rows'
                        }
                    }
                }
            } catch {
                $result.DbStatus = 'failed'
                $result.DbError = $_.Exception.Message
            } finally {
                Remove-Item -LiteralPath $tmpPy -Force -ErrorAction SilentlyContinue
            }
        }
    }
    return $result
}

function Write-PurgeSteps {
    param($Purge, [int]$Indent = 2)
    switch ($Purge.AuthStatus) {
        'removed' {
            Write-Step -Kind 'ok' -Text 'auth.json: removed opencode entry' -Indent $Indent
            Write-Detail -Text ('backup: ' + (Format-CompactPath $Purge.AuthBackup)) -Indent ($Indent + 4)
        }
        'no-entry' { Write-Step -Kind 'info' -Text 'auth.json: no opencode entry to remove' -Indent $Indent }
        'absent' { Write-Step -Kind 'info' -Text 'auth.json: not present, skipped' -Indent $Indent }
        'failed' {
            Write-Step -Kind 'fail' -Text 'auth.json: purge failed' -Indent $Indent
            Write-Detail -Text $Purge.AuthError -Indent ($Indent + 4)
        }
    }
    switch ($Purge.DbStatus) {
        'purged' {
            Write-Step -Kind 'ok' -Text ('opencode.db: purged {0} credential, {1} account, {2} control account rows' -f $Purge.Credentials, $Purge.Accounts, $Purge.ControlAccounts) -Indent $Indent
            if ($Purge.DbBackup) {
                Write-Detail -Text ('backup: ' + (Format-CompactPath $Purge.DbBackup)) -Indent ($Indent + 4)
            }
        }
        'no-rows' { Write-Step -Kind 'info' -Text 'opencode.db: no free identity rows to purge' -Indent $Indent }
        'absent' { Write-Step -Kind 'info' -Text 'opencode.db: not found, skipped' -Indent $Indent }
        'no-python' {
            Write-Step -Kind 'warn' -Text 'opencode.db: purge skipped, Python not found' -Indent $Indent
            Write-Detail -Text $Purge.DbError -Indent ($Indent + 4)
        }
        'failed' {
            Write-Step -Kind 'fail' -Text 'opencode.db: purge failed' -Indent $Indent
            Write-Detail -Text $Purge.DbError -Indent ($Indent + 4)
        }
    }
}

function Test-PurgeSuccess {
    param($Purge)
    $authOk = $Purge.AuthStatus -in @('absent', 'removed', 'no-entry')
    $dbOk = $Purge.DbStatus -in @('absent', 'purged', 'no-rows')
    return ($authOk -and $dbOk)
}

# ---------------------------------------------------------------------------
# WARP installation prompt and missing-WARP hints
# ---------------------------------------------------------------------------

function Get-WarpInstallCommands {
    if ($script:OnWindows) {
        return @('winget install --id Cloudflare.Warp -e --accept-source-agreements --accept-package-agreements')
    }
    if ($script:OnMac) {
        return @('brew install --cask cloudflare-warp')
    }
    return @(
        'sudo apt-get install -y cloudflare-warp'
        'sudo dnf install -y cloudflare-warp'
        'sudo pacman -S --noconfirm cloudflare-warp'
    )
}

function Get-TorInstallCommands {
    if ($script:OnWindows) {
        return @('winget install --id TorProject.TorBrowser -e --accept-source-agreements --accept-package-agreements')
    }
    if ($script:OnMac) {
        return @('brew install tor')
    }
    return @(
        'sudo apt-get install -y tor'
        'sudo dnf install -y tor'
        'sudo pacman -S --noconfirm tor'
    )
}

function Write-WarpMissing {
    param([string]$Message = 'warp-cli was not found on this machine.')
    $rows = @(
        '',
        @(
            @{ Text = '  ✗ '; Color = 'Red' },
            @{ Text = $Message; Color = 'Red' }
        ),
        '',
        @{ Text = '  Install Cloudflare WARP with:'; Color = 'Gray' }
    )
    foreach ($command in (Get-WarpInstallCommands)) {
        $rows += ,@(@{ Text = ('    ' + $command); Color = 'Cyan' })
    }
    $rows += ,@(@{ Text = '  Download: https://1.1.1.1/'; Color = 'Cyan' })
    $rows += ''
    $rows += ,@(
        @{ Text = '  Then re-run: '; Color = 'DarkGray' },
        @{ Text = 'cfw status'; Color = 'White' }
    )
    $rows += ''
    Write-Box -Title 'Cloudflare WARP not found' -BorderColor 'Red' -TitleColor 'Red' -Rows $rows
    Write-Host ''
}

function Invoke-WarpInstallPrompt {
    if ($env:CFW_WARP_CLI) {
        Write-WarpMissing -Message 'CFW_WARP_CLI is set, but warp-cli could not be resolved.'
        return $false
    }
    if (-not (Test-InteractiveOutput)) {
        Write-WarpMissing
        return $false
    }

    $commands = @(Get-WarpInstallCommands)
    $rows = @('')
    foreach ($command in $commands) {
        $rows += ,@(@{ Text = ('  ' + $command); Color = 'Cyan' })
    }
    $rows += ,@(@{ Text = '  Download: https://1.1.1.1/'; Color = 'Cyan' })
    $rows += ''
    Write-Box -Title 'Cloudflare WARP not found' -BorderColor 'Yellow' -TitleColor 'Yellow' -Rows $rows
    try {
        $answer = Read-Host 'Install Cloudflare WARP now? [y/N]'
    } catch {
        Write-Host ('Could not read install choice: ' + $_.Exception.Message) -ForegroundColor 'Red'
        return $false
    }
    if ($answer -notmatch '^(?i)y$') {
        Write-Host 'WARP not installed; exiting.' -ForegroundColor 'Yellow'
        return $false
    }

    $installer = $null
    $installerPath = ''
    $arguments = @()
    if ($script:OnWindows) {
        $installer = Get-Command 'winget.exe' -ErrorAction SilentlyContinue
        if (-not $installer) { $installer = Get-Command 'winget' -ErrorAction SilentlyContinue }
        if (-not $installer) {
            Write-Step -Kind 'warn' -Text 'winget was not found; install WARP from the MSI download page.'
            Write-Hint -Text 'https://developers.cloudflare.com/warp-client/get-started/windows/'
            return $false
        }
        $arguments = @('install', '--id', 'Cloudflare.Warp', '-e', '--accept-source-agreements', '--accept-package-agreements')
    } elseif ($script:OnMac) {
        $installer = Get-Command 'brew' -ErrorAction SilentlyContinue
        if (-not $installer) {
            Write-Step -Kind 'warn' -Text 'Homebrew was not found; download Cloudflare WARP manually.'
            Write-Hint -Text 'https://1.1.1.1/'
            return $false
        }
        $arguments = @('install', '--cask', 'cloudflare-warp')
    } else {
        foreach ($packageManager in @('apt-get', 'dnf', 'pacman')) {
            $installer = Get-Command $packageManager -ErrorAction SilentlyContinue
            if ($installer) { break }
        }
        if (-not $installer) {
            Write-Step -Kind 'warn' -Text 'No supported package manager was found; install WARP from Cloudflare packages.'
            Write-Hint -Text 'https://pkg.cloudflareclient.com/'
            return $false
        }
        switch ($installer.Name) {
            'apt-get' { $arguments = @('apt-get', 'install', '-y', 'cloudflare-warp') }
            'dnf' { $arguments = @('dnf', 'install', '-y', 'cloudflare-warp') }
            'pacman' { $arguments = @('pacman', '-S', '--noconfirm', 'cloudflare-warp') }
        }
        $installerPath = 'sudo'
    }
    if (-not $installerPath) {
        $installerPath = $installer.Source
        if (-not $installerPath) { $installerPath = $installer.Name }
    }

    try {
        $result = Invoke-ProcessWithSpinner -FilePath $installerPath -Arguments $arguments -Label 'Installing Cloudflare WARP' -DoneLabel 'Cloudflare WARP installer completed' -TimeoutSec 300
        if ($result.ExitCode -ne 0) {
            $errorText = [string]$result.Output
            if (-not $errorText) { $errorText = 'Installer exited with code {0}.' -f $result.ExitCode }
            Write-Step -Kind 'fail' -Text 'Cloudflare WARP installation failed' -Detail $errorText
            return $false
        }
        if (Resolve-WarpCli) { return $true }
        Write-WarpMissing -Message 'WARP still not found after installation.'
        return $false
    } catch {
        Write-Step -Kind 'fail' -Text 'Cloudflare WARP installation failed' -Detail $_.Exception.Message
        return $false
    }
}

function Invoke-OpenCodeInstallPrompt {
    if (-not (Test-InteractiveOutput)) {
        Write-Host 'OpenCode not found. Install with: npm install -g opencode-ai' -ForegroundColor 'Yellow'
        Write-Host '  macOS/Linux alternative: curl -fsSL https://opencode.ai/install | bash' -ForegroundColor 'DarkGray'
        return $false
    }

    $rows = @(
        ''
        @{ Text = '  npm install -g opencode-ai'; Color = 'Cyan' }
        @{ Text = '  macOS/Linux: curl -fsSL https://opencode.ai/install | bash'; Color = 'Cyan' }
        @{ Text = '  GitHub: https://github.com/anomalyco/opencode/releases'; Color = 'Cyan' }
        ''
    )
    Write-Box -Title 'OpenCode not found' -BorderColor 'Yellow' -TitleColor 'Yellow' -Rows $rows
    try {
        $answer = Read-Host 'Install OpenCode now? [y/N]'
    } catch {
        Write-Host ('Could not read install choice: ' + $_.Exception.Message) -ForegroundColor 'Red'
        return $false
    }
    if ($answer -notmatch '^(?i)y$') {
        Write-Host 'OpenCode not installed; skipping.' -ForegroundColor 'Yellow'
        return $false
    }

    # Determine install method per OS
    $npm = Get-Command -Name 'npm' -CommandType Application,ExternalScript -ErrorAction SilentlyContinue | Select-Object -First 1
    $brew = Get-Command -Name 'brew' -CommandType Application,ExternalScript -ErrorAction SilentlyContinue | Select-Object -First 1
    $winget = Get-Command -Name 'winget' -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1

    if ($script:OnMac -and $brew) {
        try {
            $installResult = Invoke-ProcessWithSpinner -FilePath $brew.Source -Arguments @('install', 'anomalyco/tap/opencode') -Label 'Installing OpenCode' -DoneLabel 'OpenCode installer completed' -TimeoutSec 300
            if ($installResult.ExitCode -ne 0) {
                $errorText = [string]$installResult.Output
                if (-not $errorText) { $errorText = 'brew exited with code {0}.' -f $installResult.ExitCode }
                Write-Step -Kind 'fail' -Text 'OpenCode installation failed' -Detail $errorText
                return $false
            }
            if (Resolve-OpenCode) { return $true }
            Write-Step -Kind 'fail' -Text 'OpenCode still not found after installation'
            return $false
        } catch {
            Write-Step -Kind 'fail' -Text 'OpenCode installation failed' -Detail $_.Exception.Message
            return $false
        }
    }

    if ($npm) {
        try {
            if ($script:OnWindows) {
                $commandProcessor = $env:ComSpec
                if (-not $commandProcessor) { $commandProcessor = 'cmd.exe' }
                $installResult = Invoke-ProcessWithSpinner -FilePath $commandProcessor -Arguments @('/d', '/s', '/c', 'npm install -g opencode-ai') -Label 'Installing OpenCode' -DoneLabel 'OpenCode installer completed' -TimeoutSec 300
            } else {
                $npmPath = $npm.Path
                if (-not $npmPath) { $npmPath = $npm.Source }
                $installResult = Invoke-ProcessWithSpinner -FilePath $npmPath -Arguments @('install', '-g', 'opencode-ai') -Label 'Installing OpenCode' -DoneLabel 'OpenCode installer completed' -TimeoutSec 300
            }
            if ($installResult.ExitCode -ne 0) {
                $errorText = [string]$installResult.Output
                if (-not $errorText) { $errorText = 'npm exited with code {0}.' -f $installResult.ExitCode }
                Write-Step -Kind 'fail' -Text 'OpenCode installation failed' -Detail $errorText
                return $false
            }
            if (Resolve-OpenCode) { return $true }
            Write-Step -Kind 'fail' -Text 'OpenCode still not found after installation'
            return $false
        } catch {
            Write-Step -Kind 'fail' -Text 'OpenCode installation failed' -Detail $_.Exception.Message
            return $false
        }
    }

    # No installer available
    Write-Host 'No supported package manager found (npm, brew).' -ForegroundColor 'Yellow'
    Write-Host 'Install OpenCode manually:' -ForegroundColor 'Yellow'
    Write-Host '  npm install -g opencode-ai' -ForegroundColor 'Cyan'
    Write-Host '  macOS/Linux: curl -fsSL https://opencode.ai/install | bash' -ForegroundColor 'Cyan'
    Write-Host '  Download: https://github.com/anomalyco/opencode/releases' -ForegroundColor 'Cyan'
    return $false
}

function Invoke-OpencodeStop {
    Write-CommandHeader -Name 'opencode stop' -Subtitle 'Stop the running OpenCode server process'
    $stopped = $false
    foreach ($procName in @('opencode', 'opencode.exe')) {
        $procs = Get-Process -Name $procName -ErrorAction SilentlyContinue
        foreach ($p in $procs) {
            try {
                Stop-Process -Id $p.Id -Force -ErrorAction Stop
                Write-Step -Kind 'ok' -Text ('Stopped {0} (pid {1})' -f $procName, $p.Id)
                $stopped = $true
            } catch {
                Write-Step -Kind 'warn' -Text ('Could not stop {0} (pid {1})' -f $procName, $p.Id) -Detail $_.Exception.Message
            }
        }
    }
    if (-not $stopped) {
        Write-Step -Kind 'info' -Text 'No OpenCode server process was running.'
    }
    Write-Host ''
    return 0
}

function Invoke-OpencodeStart {
    Write-CommandHeader -Name 'opencode start' -Subtitle 'Start the OpenCode server'
    $openCode = Resolve-OpenCode
    if (-not $openCode) {
        Write-Step -Kind 'fail' -Text 'OpenCode was not found on PATH.'
        Write-Hint -Text 'Install it first: npm install -g opencode-ai'
        Write-Host ''
        return 1
    }
    try {
        $startParams = @{
            FilePath = $openCode
            ArgumentList = @()
            WorkingDirectory = $HOME
        }
        if ($script:OnWindows) {
            $startParams.WindowStyle = 'Hidden'
        }
        $null = Start-Process @startParams
        Write-Step -Kind 'ok' -Text 'Started OpenCode.'
    } catch {
        Write-Step -Kind 'fail' -Text 'Could not start OpenCode' -Detail $_.Exception.Message
        Write-Host ''
        return 1
    }
    Write-Host ''
    return 0
}

function Invoke-OpencodeRestart {
    Write-CommandHeader -Name 'opencode restart' -Subtitle 'Stop and restart the OpenCode server'
    Invoke-OpencodeStop | Out-Null
    Start-Sleep -Seconds 2
    $exit = Invoke-OpencodeStart
    return $exit
}

function Invoke-TorInstallPrompt {
    if ($env:CFW_TOR) {
        Write-TorMissing -Message 'CFW_TOR is set, but tor could not be resolved.'
        return $false
    }
    if (-not (Test-InteractiveOutput)) {
        Write-TorMissing
        return $false
    }

    $commands = @(Get-TorInstallCommands)
    $rows = @('')
    foreach ($command in $commands) {
        $rows += ,@(@{ Text = ('  ' + $command); Color = 'Cyan' })
    }
    $rows += ,@(@{ Text = '  Download: https://www.torproject.org/download/'; Color = 'Cyan' })
    $rows += ''
    Write-Box -Title 'Tor not found' -BorderColor 'Yellow' -TitleColor 'Yellow' -Rows $rows
    try {
        $answer = Read-Host 'Install Tor now? [y/N]'
    } catch {
        Write-Host ('Could not read install choice: ' + $_.Exception.Message) -ForegroundColor 'Red'
        return $false
    }
    if ($answer -notmatch '^(?i)y$') {
        Write-Host 'Tor not installed; exiting.' -ForegroundColor 'Yellow'
        return $false
    }

    $installer = $null
    $installerPath = ''
    $arguments = @()
    if ($script:OnWindows) {
        $installer = Get-Command 'winget.exe' -ErrorAction SilentlyContinue
        if (-not $installer) { $installer = Get-Command 'winget' -ErrorAction SilentlyContinue }
        if (-not $installer) {
            Write-Step -Kind 'warn' -Text 'winget was not found; install Tor manually from the download page.'
            Write-Hint -Text 'https://www.torproject.org/download/'
            return $false
        }
        $arguments = @('install', '--id', 'TorProject.TorBrowser', '-e', '--accept-source-agreements', '--accept-package-agreements')
    } elseif ($script:OnMac) {
        $installer = Get-Command 'brew' -ErrorAction SilentlyContinue
        if (-not $installer) {
            Write-Step -Kind 'warn' -Text 'Homebrew was not found; download Tor manually.'
            Write-Hint -Text 'https://www.torproject.org/download/'
            return $false
        }
        $arguments = @('install', 'tor')
    } else {
        foreach ($packageManager in @('apt-get', 'dnf', 'pacman')) {
            $installer = Get-Command $packageManager -ErrorAction SilentlyContinue
            if ($installer) { break }
        }
        if (-not $installer) {
            Write-Step -Kind 'warn' -Text 'No supported package manager was found; install Tor from torproject.org.'
            Write-Hint -Text 'https://www.torproject.org/download/'
            return $false
        }
        switch ($installer.Name) {
            'apt-get' { $arguments = @('apt-get', 'install', '-y', 'tor') }
            'dnf' { $arguments = @('dnf', 'install', '-y', 'tor') }
            'pacman' { $arguments = @('pacman', '-S', '--noconfirm', 'tor') }
        }
        $installerPath = 'sudo'
    }
    if (-not $installerPath) {
        $installerPath = $installer.Source
        if (-not $installerPath) { $installerPath = $installer.Name }
    }

    try {
        $result = Invoke-ProcessWithSpinner -FilePath $installerPath -Arguments $arguments -Label 'Installing Tor' -DoneLabel 'Tor installer completed' -TimeoutSec 300
        if ($result.ExitCode -ne 0) {
            $errorText = [string]$result.Output
            if (-not $errorText) { $errorText = 'Installer exited with code {0}.' -f $result.ExitCode }
            Write-Step -Kind 'fail' -Text 'Tor installation failed' -Detail $errorText
            return $false
        }
        if (Resolve-Tor) { return $true }
        Write-TorMissing -Message 'Tor still not found after installation.'
        return $false
    } catch {
        Write-Step -Kind 'fail' -Text 'Tor installation failed' -Detail $_.Exception.Message
        return $false
    }
}
# ---------------------------------------------------------------------------
# Commands
# ---------------------------------------------------------------------------

function Invoke-Status {
    param([switch]$Json)
    if ($Json) { return (Invoke-StatusJson) }
    Write-CommandHeader -Name 'status' -Subtitle 'Current WARP, Tor, egress, and local state'
    $warp = Resolve-WarpCli
    $torPath = Resolve-Tor
    if (-not $warp -and -not $torPath) {
        if (Invoke-WarpInstallPrompt) { $warp = Resolve-WarpCli }
        if (-not $warp) { return 1 }
    }
    $prefs = Load-Prefs
    $port = [int]$script:Config.port
    if ($prefs.port) {
        $parsedPort = 0
        if ([int]::TryParse([string]$prefs.port, [ref]$parsedPort) -and $parsedPort -gt 0 -and $parsedPort -lt 65536) { $port = $parsedPort }
    }
    if ($script:PortFlagSet) { $port = [int]$script:Config.port }

    $versionText = 'unknown'
    $state = 'Not installed'
    $network = ''
    $listening = $false
    $probe = @{ Ok = $false; Ip = ''; Warp = ''; Error = '' }
    if ($warp) {
        $verRes = Invoke-External -FilePath $warp -Arguments @('--version') -TimeoutSec 8
        if ($verRes.StdOut) {
            $verLines = @($verRes.StdOut -split "\r?\n" | Where-Object { $_.Trim() } | Select-Object -First 1)
            if ($verLines.Count -gt 0) {
                $candidate = $verLines[0].Trim()
                $candidate = $candidate -replace '^(?i)warp-cli\s+', ''
                if ($candidate) { $versionText = $candidate }
            }
        }

        $statusRes = Invoke-External -FilePath $warp -Arguments @('status') -TimeoutSec 10
        $statusRaw = $statusRes.Output
        $state = ConvertTo-WarpState -Text $statusRaw
        if ($statusRaw -match '(?im)^\s*Network:\s*(.+?)\s*$') { $network = $Matches[1] }

        $listening = Test-TcpPort -HostName '127.0.0.1' -Port $port -TimeoutMs 400
        if ($listening) { $probe = Get-EgressProbe -Port $port -Silent }
    }

    $stateInfo = Get-StateDisplay -State $state
    $enabled = [bool]$prefs.enabled

    $torVersion = ''
    $torPorts = Get-TorPorts -Prefs $prefs
    $torPrefs = Get-TorPrefs -Prefs $prefs
    $torSocksPort = [int]$torPorts.SocksPort
    $torControlPort = [int]$torPorts.ControlPort
    $torState = @{ Running = $false; SocksListening = $false; ControlListening = $false }
    $torProbe = @{ Ok = $false; Ip = ''; Warp = ''; Error = '' }
    if ($torPath) {
        $torVersion = Get-TorVersion -TorPath $torPath
        $torState = Get-TorState -SocksPort $torSocksPort -ControlPort $torControlPort
        if ($torState.SocksListening) { $torProbe = Get-EgressProbe -Port $torSocksPort -Tor -Silent }
    }

    $rows = New-Object 'System.Collections.Generic.List[object]'
    $rows.Add('')
    $rows.Add((New-SectionRow 'WARP ENGINE'))
    if ($warp) {
        $rows.Add((New-KeyValueRow -Label 'warp-cli' -Value (Format-CompactPath $warp)))
        $rows.Add((New-KeyValueRow -Label 'version' -Value $versionText))
        $rows.Add((New-KeyValueRow -Label 'state' -Value @(
            @{ Text = ($stateInfo.Glyph + ' '); Color = $stateInfo.Color },
            @{ Text = $state; Color = $stateInfo.Color }
        )))
        if ($network) { $rows.Add((New-KeyValueRow -Label 'network' -Value $network)) }
    } else {
        $rows.Add((New-KeyValueRow -Label 'warp-cli' -Value @(
            @{ Text = '○ '; Color = 'Yellow' },
            @{ Text = 'not found'; Color = 'Yellow' }
        )))
        $rows.Add((New-KeyValueRow -Label 'hint' -Value @(@{ Text = 'Install Cloudflare WARP from https://1.1.1.1/'; Color = 'DarkGray' })))
    }
    $rows.Add('')
    $rows.Add((New-SectionRow 'EGRESS'))
    $rows.Add((New-KeyValueRow -Label 'proxy' -Value ('socks5h://127.0.0.1:{0}' -f $port)))
    if ($listening -and $probe.Ok) {
        $rows.Add((New-KeyValueRow -Label 'listener' -Value @(
            @{ Text = '● '; Color = 'Green' },
            @{ Text = ('listening on 127.0.0.1:{0}' -f $port); Color = 'Green' }
        )))
        $rows.Add((New-KeyValueRow -Label 'egress IP' -Value @(@{ Text = $probe.Ip; Color = 'Green' })))
        $warpText = 'unknown'
        if ($probe.Warp) { $warpText = $probe.Warp }
        $warpColor = 'Yellow'
        if ($probe.Warp -eq 'on') { $warpColor = 'Green' }
        $rows.Add((New-KeyValueRow -Label 'warp' -Value @(@{ Text = $warpText; Color = $warpColor })))
    } elseif ($listening) {
        $rows.Add((New-KeyValueRow -Label 'listener' -Value @(
            @{ Text = '● '; Color = 'Green' },
            @{ Text = ('listening on 127.0.0.1:{0}' -f $port); Color = 'Green' }
        )))
        $rows.Add((New-KeyValueRow -Label 'egress IP' -Value @(@{ Text = 'probe failed'; Color = 'Yellow' })))
        if ($probe.Error) {
            $briefErr = Get-BriefText -Text $probe.Error -MaxLength 48
            if ($briefErr) {
                $rows.Add((New-KeyValueRow -Label 'probe' -Value @(@{ Text = $briefErr; Color = 'DarkGray' })))
            }
        }
    } else {
        $rows.Add((New-KeyValueRow -Label 'listener' -Value @(
            @{ Text = '○ '; Color = 'Yellow' },
            @{ Text = ('not listening on 127.0.0.1:{0}' -f $port); Color = 'Yellow' }
        )))
        $rows.Add((New-KeyValueRow -Label 'egress IP' -Value @(@{ Text = 'unavailable (proxy not connected)'; Color = 'DarkGray' })))
    }
    $rows.Add('')
    $rows.Add((New-SectionRow 'TOR'))
    if ($torPath) {
        $torOn = [bool]$torState.Running
        if ($torOn) {
            $rows.Add((New-KeyValueRow -Label 'tor' -Value @(
                @{ Text = '● on'; Color = 'Green' },
                @{ Text = (' · running on 127.0.0.1:{0}' -f $torSocksPort); Color = 'DarkGray' }
            )))
        } else {
            $rows.Add((New-KeyValueRow -Label 'tor' -Value @(@{ Text = '○ off'; Color = 'Yellow' })))
        }
        $rows.Add((New-KeyValueRow -Label 'binary' -Value (Format-CompactPath $torPath)))
        $rows.Add((New-KeyValueRow -Label 'version' -Value $torVersion))
        $socksText = 'not listening'
        $socksColor = 'Yellow'
        if ($torState.SocksListening) { $socksText = 'listening'; $socksColor = 'Green' }
        $rows.Add((New-KeyValueRow -Label 'SOCKS5' -Value @(
            @{ Text = ('socks5h://127.0.0.1:{0}' -f $torSocksPort); Color = 'White' },
            @{ Text = (' · ' + $socksText); Color = $socksColor }
        )))
        $controlText = 'not listening'
        $controlColor = 'Yellow'
        if ($torState.ControlListening) { $controlText = 'listening'; $controlColor = 'Green' }
        $rows.Add((New-KeyValueRow -Label 'control' -Value @(
            @{ Text = ('127.0.0.1:{0}' -f $torControlPort); Color = 'White' },
            @{ Text = (' · ' + $controlText); Color = $controlColor }
        )))
        if ($torState.SocksListening -and $torProbe.Ok) {
            $torWarp = 'unknown'
            if ($torProbe.Warp) { $torWarp = $torProbe.Warp }
            $rows.Add((New-KeyValueRow -Label 'Tor IP' -Value @(
                @{ Text = $torProbe.Ip; Color = 'Green' },
                @{ Text = (' · via tor · warp {0}' -f $torWarp); Color = 'DarkGray' }
            )))
        } elseif ($torState.SocksListening) {
            $rows.Add((New-KeyValueRow -Label 'Tor IP' -Value @(@{ Text = 'probe failed'; Color = 'Yellow' })))
            if ($torProbe.Error) {
                $briefTorErr = Get-BriefText -Text $torProbe.Error -MaxLength 48
                if ($briefTorErr) {
                    $rows.Add((New-KeyValueRow -Label 'probe' -Value @(@{ Text = $briefTorErr; Color = 'DarkGray' })))
                }
            }
        } else {
            $rows.Add((New-KeyValueRow -Label 'Tor IP' -Value @(@{ Text = 'unavailable (tor not running)'; Color = 'DarkGray' })))
        }
        $torPrefsText = 'disabled'
        $torPrefsColor = 'Yellow'
        if ($torPrefs.enabled) { $torPrefsText = 'enabled'; $torPrefsColor = 'Green' }
        $rows.Add((New-KeyValueRow -Label 'prefs' -Value @(
            @{ Text = ('tor ' + $torPrefsText); Color = $torPrefsColor },
            @{ Text = (' · socks port {0}' -f $torSocksPort); Color = 'DarkGray' }
        )))
    } else {
        $rows.Add((New-KeyValueRow -Label 'tor' -Value @(@{ Text = '○ off'; Color = 'Yellow' })))
        $rows.Add((New-KeyValueRow -Label 'binary' -Value @(@{ Text = 'tor not found'; Color = 'Yellow' })))
        $rows.Add((New-KeyValueRow -Label 'hint' -Value @(@{ Text = 'Install Tor from https://www.torproject.org/download/'; Color = 'DarkGray' })))
        if ($torPrefs.enabled) {
            $rows.Add((New-KeyValueRow -Label 'prefs' -Value @(@{ Text = 'tor enabled in prefs but tor is not installed'; Color = 'Yellow' })))
        }
    }
    $rows.Add('')
    $rows.Add((New-SectionRow 'LOCAL STATE'))
    if ($enabled) {
        $rows.Add((New-KeyValueRow -Label 'prefs' -Value @(
            @{ Text = 'enabled'; Color = 'Green' },
            @{ Text = (' · port {0}' -f $port); Color = 'DarkGray' }
        )))
    } else {
        $rows.Add((New-KeyValueRow -Label 'prefs' -Value @(
            @{ Text = 'disabled'; Color = 'Yellow' },
            @{ Text = (' · port {0}' -f $port); Color = 'DarkGray' }
        )))
    }
    $rows.Add((New-KeyValueRow -Label 'prefs file' -Value (Format-CompactPath $PrefsFile)))
    if (Test-Path -LiteralPath $DbFile) {
        $sizeText = 'unknown size'
        try { $sizeText = Format-Size -Bytes ((Get-Item -LiteralPath $DbFile).Length) } catch { }
        $rows.Add((New-KeyValueRow -Label 'engine DB' -Value @(
            @{ Text = 'opencode.db'; Color = 'White' },
            @{ Text = ' · '; Color = 'DarkGray' },
            @{ Text = $sizeText; Color = 'Green' }
        )))
    } else {
        $rows.Add((New-KeyValueRow -Label 'engine DB' -Value @(@{ Text = 'opencode.db not found'; Color = 'Yellow' })))
    }
    $rows.Add((New-KeyValueRow -Label 'engine home' -Value (Format-CompactPath $EngineHome)))
    $openCode = Resolve-OpenCode
    $openCodeStatus = 'not found'
    if ($openCode) { $openCodeStatus = Format-CompactPath $openCode }
    $rows.Add((New-KeyValueRow -Label 'OpenCode' -Value $openCodeStatus))
    $backupCount = 0
    if (Test-Path -LiteralPath $BackupDir) {
        try { $backupCount = @(Get-ChildItem -LiteralPath $BackupDir -Force -ErrorAction SilentlyContinue).Count } catch { $backupCount = 0 }
    }
    $backupLabel = 'items'
    if ($backupCount -eq 1) { $backupLabel = 'item' }
    $rows.Add((New-KeyValueRow -Label 'backups' -Value @(
        @{ Text = ('{0} {1}' -f $backupCount, $backupLabel); Color = 'White' },
        @{ Text = (' · ' + (Format-CompactPath $BackupDir)); Color = 'DarkGray' }
    )))

    $nextCommand = 'cfw enable'
    $nextWhy = 'connect WARP and route through the proxy'
    if ($warp -and $state -eq 'Connected' -and $enabled) {
        $nextCommand = 'cfw rotate'
        $nextWhy = 'switch to a fresh WARP egress identity'
    } elseif ($torPath -and $torState.Running -and $torPrefs.enabled) {
        $nextCommand = 'cfw tor rotate'
        $nextWhy = 'switch to a new Tor circuit'
    } elseif ($warp -and $state -eq 'Connected') {
        $nextCommand = 'cfw enable'
        $nextWhy = 'mark egress enabled in prefs'
    } elseif ($torPath -and $torState.Running) {
        $nextCommand = 'cfw tor enable'
        $nextWhy = 'mark Tor egress enabled in prefs'
    } elseif (-not $warp -and $torPath) {
        $nextCommand = 'cfw tor enable'
        $nextWhy = 'start Tor and route through SOCKS5'
    }
    $rows.Add('')
    $rows.Add((New-KeyValueRow -Label 'next' -Value @(
        @{ Text = $nextCommand; Color = 'Cyan' },
        @{ Text = ('  ' + $nextWhy); Color = 'DarkGray' }
    )))
    $rows.Add('')

    Write-Box -Title 'cfw · status' -Rows $rows
    Write-Host ''
    return 0
}

function Invoke-Enable {
    Write-CommandHeader -Name 'enable' -Subtitle 'Connect WARP in proxy mode and save egress prefs'
    $warp = Resolve-WarpCli
    if (-not $warp) {
        if (Invoke-WarpInstallPrompt) { $warp = Resolve-WarpCli } else { return 1 }
        if (-not $warp) { return 1 }
    }
    $port = [int]$script:Config.port
    $ok = Connect-WarpProxy -WarpCli $warp -Port $port -ShowProgress
    if (-not $ok) {
        Write-Host ''
        Write-Step -Kind 'fail' -Text 'Enable failed'
        Write-Hint -Text 'Check WARP manually: warp-cli status'
        Write-Hint -Text 'Prefs were not changed.'
        return 1
    }
    $listening = Wait-Spinner -Label ('Waiting for proxy listener on 127.0.0.1:{0}' -f $port) -DoneLabel ('Proxy listening on 127.0.0.1:{0}' -f $port) -TimeoutSec 8 -PollMs 250 -Condition { Test-TcpPort -HostName '127.0.0.1' -Port $port -TimeoutMs 300 }
    $probe = @{ Ok = $false; Ip = ''; Warp = ''; Error = '' }
    if ($listening) {
        $probe = Get-EgressProbe -Port $port
    } else {
        Write-Step -Kind 'warn' -Text ('Proxy listener is not up on 127.0.0.1:{0}' -f $port)
        Write-Hint -Text 'WARP is connected but the local proxy port did not open yet.'
    }
    try {
        $prefs = Load-Prefs
        $prefs.enabled = $true
        $prefs.port = $port
        Save-Prefs -Prefs $prefs
    } catch {
        Write-Step -Kind 'fail' -Text 'Could not save prefs' -Detail $_.Exception.Message
        return 1
    }

    $proxyUrl = 'socks5h://127.0.0.1:{0}' -f $port
    $box = New-Object 'System.Collections.Generic.List[object]'
    $box.Add('')
    $box.Add((New-SectionRow 'Apply to the engine shell'))
    foreach ($name in @('$env:HTTP_PROXY', '$env:HTTPS_PROXY', '$env:ALL_PROXY')) {
        $box.Add(@(
            @{ Text = '    '; Color = 'White' },
            @{ Text = $name.PadRight(16); Color = 'Cyan' },
            @{ Text = ' = '; Color = 'DarkGray' },
            @{ Text = ('"' + $proxyUrl + '"'); Color = 'Green' }
        ))
    }
    $box.Add('')
    if ($probe.Ok) {
        $warpValue = 'unknown'
        if ($probe.Warp) { $warpValue = $probe.Warp }
        $box.Add((New-KeyValueRow -Label 'Egress IP' -Value @(
            @{ Text = $probe.Ip; Color = 'Green' },
            @{ Text = (' · warp {0}' -f $warpValue); Color = 'DarkGray' }
        )))
    } else {
        $box.Add((New-KeyValueRow -Label 'Egress IP' -Value @(@{ Text = 'unavailable (probe failed)'; Color = 'Yellow' })))
    }
    $box.Add((New-KeyValueRow -Label 'Prefs' -Value @(
        @{ Text = 'enabled'; Color = 'Green' },
        @{ Text = (' · port {0}' -f $port); Color = 'DarkGray' }
    )))
    $box.Add((New-KeyValueRow -Label 'Prefs file' -Value (Format-CompactPath $PrefsFile)))
    $box.Add((New-KeyValueRow -Label 'Next' -Value 'Restart the engine manually to pick up the proxy.'))
    $box.Add('')
    Write-Host ''
    Write-Box -Title 'egress enabled' -Rows $box
    Write-Host ''
    return 0
}

function Invoke-Disable {
    Write-CommandHeader -Name 'disable' -Subtitle 'Mark egress disabled and show how to unset the proxy'
    try {
        $prefs = Load-Prefs
        $prefs.enabled = $false
        if (-not $prefs.port) { $prefs.port = 40000 }
        Save-Prefs -Prefs $prefs
    } catch {
        Write-Step -Kind 'fail' -Text 'Could not update prefs' -Detail $_.Exception.Message
        return 1
    }
    Write-Step -Kind 'ok' -Text ('Egress disabled in prefs ({0})' -f (Format-CompactPath $PrefsFile))
    Write-Step -Kind 'info' -Text 'WARP itself was not disconnected. Run "warp-cli disconnect" to stop it.'
    Write-Host ''
    $rows = @(
        '',
        (New-SectionRow 'PowerShell'),
        @(
            @{ Text = '    '; Color = 'White' },
            @{ Text = 'Remove-Item Env:HTTP_PROXY, Env:HTTPS_PROXY, `'; Color = 'Cyan' }
        ),
        @(
            @{ Text = '      '; Color = 'White' },
            @{ Text = 'Env:ALL_PROXY -ErrorAction SilentlyContinue'; Color = 'Cyan' }
        ),
        '',
        (New-SectionRow 'bash / sh'),
        @(
            @{ Text = '    '; Color = 'White' },
            @{ Text = 'unset HTTP_PROXY HTTPS_PROXY ALL_PROXY http_proxy https_proxy all_proxy'; Color = 'Cyan' }
        ),
        ''
    )
    Write-Box -Title 'unset in the engine shell' -Rows $rows
    Write-Host ''
    return 0
}

function Invoke-TorStatus {
    Write-CommandHeader -Name 'tor status' -Subtitle 'Tor binary, state, ports, and egress IP through Tor'
    $torPath = Resolve-Tor
    if (-not $torPath) {
        if (Invoke-TorInstallPrompt) { $torPath = Resolve-Tor } else { return 1 }
        if (-not $torPath) { return 1 }
    }
    $prefs = Load-Prefs
    $ports = Get-TorPorts -Prefs $prefs
    $torPrefs = $ports.Saved
    $socksPort = [int]$ports.SocksPort
    $controlPort = [int]$ports.ControlPort
    $versionText = Get-TorVersion -TorPath $torPath
    $state = Get-TorState -SocksPort $socksPort -ControlPort $controlPort
    $probe = @{ Ok = $false; Ip = ''; Warp = ''; Error = '' }
    if ($state.SocksListening) { $probe = Get-EgressProbe -Port $socksPort -Tor }

    $rows = New-Object 'System.Collections.Generic.List[object]'
    $rows.Add('')
    $rows.Add((New-SectionRow 'TOR ENGINE'))
    if ($state.Running) {
        $rows.Add((New-KeyValueRow -Label 'tor' -Value @(
            @{ Text = '● on'; Color = 'Green' },
            @{ Text = ' · running'; Color = 'DarkGray' }
        )))
    } else {
        $rows.Add((New-KeyValueRow -Label 'tor' -Value @(@{ Text = '○ off'; Color = 'Yellow' })))
    }
    $rows.Add((New-KeyValueRow -Label 'binary' -Value (Format-CompactPath $torPath)))
    $rows.Add((New-KeyValueRow -Label 'version' -Value $versionText))
    $socksText = 'not listening'
    $socksColor = 'Yellow'
    if ($state.SocksListening) { $socksText = 'listening'; $socksColor = 'Green' }
    $rows.Add((New-KeyValueRow -Label 'SOCKS5' -Value @(
        @{ Text = ('socks5h://127.0.0.1:{0}' -f $socksPort); Color = 'White' },
        @{ Text = (' · ' + $socksText); Color = $socksColor }
    )))
    $controlText = 'not listening'
    $controlColor = 'Yellow'
    if ($state.ControlListening) { $controlText = 'listening'; $controlColor = 'Green' }
    $rows.Add((New-KeyValueRow -Label 'control' -Value @(
        @{ Text = ('127.0.0.1:{0}' -f $controlPort); Color = 'White' },
        @{ Text = (' · ' + $controlText); Color = $controlColor }
    )))
    $rows.Add('')
    $rows.Add((New-SectionRow 'TOR EGRESS'))
    if ($state.SocksListening -and $probe.Ok) {
        $warpText = 'unknown'
        if ($probe.Warp) { $warpText = $probe.Warp }
        $rows.Add((New-KeyValueRow -Label 'Tor IP' -Value @(
            @{ Text = $probe.Ip; Color = 'Green' },
            @{ Text = (' · via socks5h://127.0.0.1:{0} · warp {1}' -f $socksPort, $warpText); Color = 'DarkGray' }
        )))
    } elseif ($state.SocksListening) {
        $rows.Add((New-KeyValueRow -Label 'Tor IP' -Value @(@{ Text = 'probe failed'; Color = 'Yellow' })))
        if ($probe.Error) {
            $briefErr = Get-BriefText -Text $probe.Error -MaxLength 60
            if ($briefErr) { $rows.Add((New-KeyValueRow -Label 'probe' -Value @(@{ Text = $briefErr; Color = 'DarkGray' }))) }
        }
    } else {
        $rows.Add((New-KeyValueRow -Label 'Tor IP' -Value @(@{ Text = 'unavailable (tor not running)'; Color = 'DarkGray' })))
    }
    $prefsText = 'tor disabled'
    $prefsColor = 'Yellow'
    if ($torPrefs.enabled) { $prefsText = 'tor enabled'; $prefsColor = 'Green' }
    $rows.Add((New-KeyValueRow -Label 'prefs' -Value @(
        @{ Text = $prefsText; Color = $prefsColor },
        @{ Text = (' · socks port {0} · control port {1}' -f $socksPort, $controlPort); Color = 'DarkGray' }
    )))
    if ($torPrefs.managed -and (Test-TorProcess -ProcessId ([int]$torPrefs.pid))) {
        $rows.Add((New-KeyValueRow -Label 'process' -Value ('managed by cfw · pid {0}' -f $torPrefs.pid)))
    } elseif ($state.Running) {
        $rows.Add((New-KeyValueRow -Label 'process' -Value 'not started by cfw'))
    }
    if ($state.Running) {
        $rows.Add((New-KeyValueRow -Label 'next' -Value @(
            @{ Text = 'cfw tor rotate'; Color = 'Cyan' },
            @{ Text = '  request a new Tor circuit'; Color = 'DarkGray' }
        )))
    } else {
        $rows.Add((New-KeyValueRow -Label 'next' -Value @(
            @{ Text = 'cfw tor enable'; Color = 'Cyan' },
            @{ Text = '  start Tor and verify egress'; Color = 'DarkGray' }
        )))
    }
    $rows.Add('')
    Write-Box -Title 'cfw · tor' -Rows $rows
    Write-Host ''
    return 0
}

function Invoke-TorEnable {
    Write-CommandHeader -Name 'tor enable' -Subtitle 'Start Tor, verify egress through Tor, and save Tor prefs'
    $torPath = Resolve-Tor
    if (-not $torPath) {
        if (Invoke-TorInstallPrompt) { $torPath = Resolve-Tor } else { return 1 }
        if (-not $torPath) { return 1 }
    }
    $prefs = Load-Prefs
    try {
        $ports = Get-TorPorts -Prefs $prefs
    } catch {
        Write-Step -Kind 'fail' -Text 'Tor port configuration conflict' -Detail $_.Exception.Message
        Write-Hint -Text 'Set torSocksPort and torControlPort with "cfw config set".'
        return 1
    }
    $saved = $ports.Saved
    $socksPort = [int]$ports.SocksPort
    $controlPort = [int]$ports.ControlPort

    # Stop a cfw-managed Tor that is running on different ports before starting on the requested ports.
    $stoppedOld = $false
    $oldManagedPid = 0
    if ($saved.managed -and $saved.pid -gt 0 -and (Test-TorProcess -ProcessId ([int]$saved.pid))) { $oldManagedPid = [int]$saved.pid }
    if ($oldManagedPid -gt 0 -and (([int]$saved.socksPort -ne $socksPort) -or ([int]$saved.controlPort -ne $controlPort))) {
        Write-Step -Kind 'info' -Text ('Tor ports changed (was socks {0}, control {1}); stopping the cfw-managed Tor process (pid {2})' -f ([int]$saved.socksPort), ([int]$saved.controlPort), $oldManagedPid)
        if (-not (Stop-TorProcess -ProcessId $oldManagedPid -TimeoutSec 6)) {
            Write-Step -Kind 'fail' -Text ('Could not stop the cfw-managed Tor process (pid {0})' -f $oldManagedPid)
            Write-Hint -Text 'Stop it manually, then retry "cfw tor enable".'
            return 1
        }
        Set-TorPrefsInactive
        $stoppedOld = $true
        $oldManagedPid = 0
        $saved.managed = $false
        $saved.pid = 0
    }

    $state = Get-TorState -SocksPort $socksPort -ControlPort $controlPort
    $managed = $false
    $managedPid = 0
    $startedByUs = $false
    if ($state.SocksListening) {
        # Never trust a bare listener on socksPort: probe it through SOCKS5 and confirm it is Tor
        # through an authenticated control port or a running process that cfw started on these ports.
        $managedCandidate = ($saved.managed -and $saved.pid -gt 0 -and (Test-TorProcess -ProcessId ([int]$saved.pid)))
        $identityProbe = Get-EgressProbe -Port $socksPort -Tor -Silent
        $controlVerified = $false
        $controlDetail = ('control port 127.0.0.1:{0} is not listening' -f $controlPort)
        if ($state.ControlListening) {
            $sig = Send-TorNewNym -ControlPort $controlPort -TimeoutMs 2000
            if ($sig.Ok) {
                $controlVerified = $true
            } else {
                $controlDetail = ('control port authentication failed: ' + [string]$sig.Error)
            }
        }
        if ($identityProbe.Ok -and ($controlVerified -or $managedCandidate)) {
            Write-Step -Kind 'ok' -Text ('Tor is already listening on 127.0.0.1:{0}' -f $socksPort)
            if ($managedCandidate) {
                $managed = $true
                $managedPid = [int]$saved.pid
                Write-Step -Kind 'info' -Text ('Using the cfw-managed Tor process (pid {0})' -f $managedPid)
            } else {
                Write-Step -Kind 'info' -Text 'Confirmed Tor through the control port; leaving the existing process untouched'
            }
        } else {
            Write-Step -Kind 'fail' -Text ('Port {0} is occupied by a non-Tor listener' -f $socksPort)
            if (-not $identityProbe.Ok) {
                $probeDetail = Get-BriefText -Text ([string]$identityProbe.Error) -MaxLength 80
                if (-not $probeDetail) { $probeDetail = 'SOCKS egress probe failed' }
                Write-Detail -Text ('SOCKS probe through 127.0.0.1:{0} failed: {1}' -f $socksPort, $probeDetail)
                if (-not $controlVerified) { Write-Detail -Text $controlDetail }
            } else {
                Write-Detail -Text ('Tor control port check failed: {0}' -f $controlDetail)
            }
            Write-Hint -Text ('Change the port with "cfw config set torSocksPort <port>" and retry "cfw tor enable".')
            if (-not $stoppedOld) { Write-Hint -Text 'Prefs were not changed.' }
            return 1
        }
    } else {
        if ($saved.managed -and $saved.pid -gt 0 -and (Test-TorProcess -ProcessId ([int]$saved.pid))) {
            Write-Step -Kind 'info' -Text ('Stopping the cfw-managed Tor process (pid {0}) before restarting' -f ([int]$saved.pid))
            if (-not (Stop-TorProcess -ProcessId ([int]$saved.pid) -TimeoutSec 6)) {
                Write-Step -Kind 'fail' -Text ('Could not stop the cfw-managed Tor process (pid {0})' -f ([int]$saved.pid))
                return 1
            }
            Set-TorPrefsInactive
            $stoppedOld = $true
        }
        Write-Step -Kind 'info' -Text ('Starting Tor with SOCKS5 on 127.0.0.1:{0} and control port 127.0.0.1:{1}' -f $socksPort, $controlPort)
        try {
            $managedPid = Start-TorManaged -TorPath $torPath -SocksPort $socksPort -ControlPort $controlPort
            $managed = $true
            $startedByUs = $true
        } catch {
            Write-Step -Kind 'fail' -Text 'Could not start Tor' -Detail $_.Exception.Message
            if ($stoppedOld) { Write-Hint -Text 'Tor prefs were marked disabled.' }
            return 1
        }
        $listening = Wait-Spinner -Label ('Waiting for Tor SOCKS listener on 127.0.0.1:{0}' -f $socksPort) -DoneLabel ('Tor SOCKS listener on 127.0.0.1:{0}' -f $socksPort) -TimeoutSec 45 -PollMs 300 -Condition {
            if (-not (Test-TorProcess -ProcessId $managedPid)) {
                $tail = Get-TorLogTail
                if (-not $tail) { $tail = 'tor process exited' }
                throw $tail
            }
            Test-TcpPort -HostName '127.0.0.1' -Port $socksPort -TimeoutMs 300
        }
        if (-not $listening) {
            Write-Step -Kind 'fail' -Text ('Tor did not open SOCKS5 port 127.0.0.1:{0}' -f $socksPort)
            $tail = Get-TorLogTail
            if ($tail) { Write-Detail -Text $tail -Indent 6 }
            Write-Hint -Text ('Check the Tor log: ' + (Format-CompactPath $TorDaemonLog))
            if ($startedByUs) { $null = Stop-TorProcess -ProcessId $managedPid -TimeoutSec 4 }
            if ($stoppedOld) { Write-Hint -Text 'Tor prefs were marked disabled.' } else { Write-Hint -Text 'Prefs were not changed.' }
            return 1
        }
        Write-Step -Kind 'ok' -Text ('Started Tor (pid {0})' -f $managedPid)
    }

    $probe = @{ Ok = $false; Ip = ''; Warp = ''; Error = '' }
    $probeAttempts = 4
    for ($attempt = 1; $attempt -le $probeAttempts; $attempt++) {
        $probe = Get-EgressProbe -Port $socksPort -Tor
        if ($probe.Ok) { break }
        if ($attempt -lt $probeAttempts) {
            Write-Step -Kind 'info' -Text ('Tor circuit is not ready (probe {0} of {1}); waiting 4s' -f $attempt, $probeAttempts)
            Show-Pause -Seconds 4 -Label 'Waiting for Tor to bootstrap'
        }
    }
    if (-not $probe.Ok) {
        Write-Step -Kind 'fail' -Text 'Tor is listening, but the egress probe through Tor failed'
        if ($startedByUs) {
            $null = Stop-TorProcess -ProcessId $managedPid -TimeoutSec 4
            Write-Hint -Text 'Stopped the Tor process that cfw started.'
        }
        if ($stoppedOld) { Write-Hint -Text 'Tor prefs were marked disabled.' } else { Write-Hint -Text 'Prefs were not changed.' }
        return 1
    }
    if ($managed -and -not (Test-TorProcess -ProcessId $managedPid)) {
        Write-Step -Kind 'fail' -Text ('The Tor process started by cfw (pid {0}) exited before egress was verified' -f $managedPid)
        if ($stoppedOld) { Write-Hint -Text 'Tor prefs were marked disabled.' } else { Write-Hint -Text 'Prefs were not changed.' }
        return 1
    }

    $finalPid = 0
    if ($managed) { $finalPid = $managedPid }
    try {
        $prefs = Load-Prefs
        Save-TorPrefs -Prefs $prefs -Values @{
            enabled = $true
            socksPort = $socksPort
            port = $socksPort
            controlPort = $controlPort
            managed = [bool]$managed
            pid = [int]$finalPid
        }
        Save-Prefs -Prefs $prefs
    } catch {
        Write-Step -Kind 'fail' -Text 'Could not save prefs' -Detail $_.Exception.Message
        return 1
    }

    $proxyUrl = 'socks5h://127.0.0.1:{0}' -f $socksPort
    $box = New-Object 'System.Collections.Generic.List[object]'
    $box.Add('')
    $box.Add((New-SectionRow 'Apply to the engine shell (PowerShell)'))
    foreach ($name in @('$env:HTTP_PROXY', '$env:HTTPS_PROXY', '$env:ALL_PROXY')) {
        $box.Add(@(
            @{ Text = '    '; Color = 'White' },
            @{ Text = $name.PadRight(16); Color = 'Cyan' },
            @{ Text = ' = '; Color = 'DarkGray' },
            @{ Text = ('"' + $proxyUrl + '"'); Color = 'Green' }
        ))
    }
    $box.Add('')
    $box.Add((New-SectionRow 'Apply to the engine shell (bash)'))
    foreach ($name in @('HTTP_PROXY', 'HTTPS_PROXY', 'ALL_PROXY')) {
        $box.Add(@(
            @{ Text = '    '; Color = 'White' },
            @{ Text = ('export {0}="{1}"' -f $name, $proxyUrl); Color = 'Green' }
        ))
    }
    $box.Add('')
    $box.Add((New-KeyValueRow -Label 'Tor IP' -Value @(
        @{ Text = $probe.Ip; Color = 'Green' },
        @{ Text = ' · via tor'; Color = 'DarkGray' }
    )))
    $box.Add((New-KeyValueRow -Label 'Prefs' -Value @(
        @{ Text = 'tor enabled'; Color = 'Green' },
        @{ Text = (' · socks port {0} · control port {1}' -f $socksPort, $controlPort); Color = 'DarkGray' }
    )))
    $box.Add((New-KeyValueRow -Label 'Prefs file' -Value (Format-CompactPath $PrefsFile)))
    $box.Add((New-KeyValueRow -Label 'Note' -Value 'WARP and Tor can both stay enabled. Proxy env chooses one egress per shell.'))
    $box.Add((New-KeyValueRow -Label 'Next' -Value 'Restart the engine manually to pick up the Tor proxy.'))
    $box.Add('')
    Write-Host ''
    Write-Box -Title 'tor enabled' -Rows $box
    Write-Host ''
    return 0
}

function Invoke-TorDisable {
    Write-CommandHeader -Name 'tor disable' -Subtitle 'Stop cfw-started Tor and mark Tor disabled in prefs'
    $prefs = Load-Prefs
    $ports = Get-TorPorts -Prefs $prefs
    $saved = $ports.Saved
    $socksPort = [int]$ports.SocksPort
    $controlPort = [int]$ports.ControlPort
    $external = $false
    $stopFailed = $false
    if ($saved.managed -and $saved.pid -gt 0) {
        $pidToStop = [int]$saved.pid
        if (Test-TorProcess -ProcessId $pidToStop) {
            try {
                Stop-Process -Id $pidToStop -Force -ErrorAction Stop
            } catch {
                Write-Step -Kind 'warn' -Text ('Could not stop Tor process {0}' -f $pidToStop) -Detail $_.Exception.Message
                $stopFailed = $true
            }
            if (-not $stopFailed) {
                $exited = Wait-Spinner -Label ('Waiting for Tor process {0} to exit' -f $pidToStop) -DoneLabel ('Stopped Tor process {0}' -f $pidToStop) -TimeoutSec 6 -PollMs 150 -Condition { -not (Test-TorProcess -ProcessId $pidToStop) }
                if (-not $exited) { $stopFailed = $true }
            }
        } else {
            Write-Step -Kind 'info' -Text ('Tor process {0} is not running' -f $pidToStop)
        }
    } else {
        $state = Get-TorState -SocksPort $socksPort -ControlPort $controlPort
        if ($state.Running) {
            $external = $true
            Write-Step -Kind 'warn' -Text 'Tor is running but was not started by cfw; leaving the process running'
        } else {
            Write-Step -Kind 'info' -Text 'Tor is not running'
        }
    }
    try {
        $prefs = Load-Prefs
        $values = @{ enabled = $false; socksPort = $socksPort; port = $socksPort; controlPort = $controlPort }
        if (-not $stopFailed) { $values.managed = $false; $values.pid = 0 }
        Save-TorPrefs -Prefs $prefs -Values $values
        Save-Prefs -Prefs $prefs
        Write-Step -Kind 'ok' -Text ('Tor disabled in prefs ({0})' -f (Format-CompactPath $PrefsFile))
    } catch {
        Write-Step -Kind 'fail' -Text 'Could not update prefs' -Detail $_.Exception.Message
        return 1
    }
    if ($external) {
        Write-Step -Kind 'info' -Text 'Stop the existing Tor process from Tor Browser or your service manager if you want it off.'
    }
    if ($stopFailed) {
        Write-Hint -Text 'The managed Tor process is still running; retry "cfw tor disable".'
        return 1
    }
    $rows = @(
        '',
        (New-SectionRow 'PowerShell'),
        @(
            @{ Text = '    '; Color = 'White' },
            @{ Text = 'Remove-Item Env:ALL_PROXY, Env:HTTP_PROXY, Env:HTTPS_PROXY -ErrorAction SilentlyContinue'; Color = 'Cyan' }
        ),
        '',
        (New-SectionRow 'bash / sh'),
        @(
            @{ Text = '    '; Color = 'White' },
            @{ Text = 'unset ALL_PROXY HTTP_PROXY HTTPS_PROXY all_proxy http_proxy https_proxy'; Color = 'Cyan' }
        ),
        ''
    )
    Write-Box -Title 'unset in the engine shell' -Rows $rows
    Write-Host ''
    return 0
}

function Invoke-TorRotate {
    Write-CommandHeader -Name 'tor rotate' -Subtitle 'Request a new Tor circuit and verify a new egress IP'
    $prefs = Load-Prefs
    $torPath = Resolve-Tor
    if (-not $torPath) {
        if (Invoke-TorInstallPrompt) { $torPath = Resolve-Tor } else { return 1 }
        if (-not $torPath) { return 1 }
    }
    try {
        $ports = Get-TorPorts -Prefs $prefs
    } catch {
        Write-Step -Kind 'fail' -Text 'Tor port configuration conflict' -Detail $_.Exception.Message
        Write-Hint -Text 'Set torSocksPort and torControlPort with "cfw config set".'
        return 1
    }
    $saved = $ports.Saved
    $socksPort = [int]$ports.SocksPort
    $controlPort = [int]$ports.ControlPort
    $state = Get-TorState -SocksPort $socksPort -ControlPort $controlPort
    if (-not $state.SocksListening) {
        Write-Step -Kind 'fail' -Text ('Tor is not running on 127.0.0.1:{0}' -f $socksPort)
        Write-Hint -Text 'Run "cfw tor enable" first.'
        return 1
    }
    $maxAttempts = [int]$script:Config.maxAttempts
    if ($maxAttempts -lt 1) { $maxAttempts = 1 }
    if ($maxAttempts -gt 3) { $maxAttempts = 3 }

    $before = Get-EgressProbe -Port $socksPort -Tor
    if (-not $before.Ok) {
        Write-Step -Kind 'fail' -Text 'Current Tor egress probe failed; cannot verify a rotation'
        Write-Hint -Text 'Check Tor connectivity, then retry "cfw tor rotate".'
        Write-TorAttemptLog ('rotate: aborted, current egress probe failed ({0})' -f (Get-BriefText -Text $before.Error -MaxLength 80))
        return 1
    }
    Write-Step -Kind 'ok' -Text ('Current Tor egress IP {0}' -f $before.Ip)
    Write-TorAttemptLog ('rotate: start, current IP {0}, socks 127.0.0.1:{1}, control 127.0.0.1:{2}' -f $before.Ip, $socksPort, $controlPort)

    $managed = [bool]($saved.managed -and $saved.pid -gt 0 -and (Test-TorProcess -ProcessId ([int]$saved.pid)))
    $managedPid = 0
    if ($managed) { $managedPid = [int]$saved.pid }
    $torPath = $null
    $rotated = $false
    $rotatedAttempt = 0
    $lastIp = ''
    $lastError = ''

    for ($attempt = 1; $attempt -le $maxAttempts; $attempt++) {
        Write-AttemptHeader -Attempt $attempt -Total $maxAttempts
        $signalOk = $false
        if ($state.ControlListening) {
            $sig = Send-TorNewNym -ControlPort $controlPort
            if ($sig.Ok) {
                Write-Step -Kind 'ok' -Text 'Sent NEWNYM on the Tor control port' -Indent 4
                $signalOk = $true
            } else {
                Write-Step -Kind 'warn' -Text 'Control port NEWNYM failed' -Detail $sig.Error -Indent 4
            }
        } else {
            Write-Step -Kind 'warn' -Text ('Tor control port 127.0.0.1:{0} is not listening' -f $controlPort) -Indent 4
        }
        if (-not $signalOk) {
            if ($managed) {
                # The tor binary is only needed when the control port cannot rotate and cfw must restart Tor.
                if (-not $torPath) { $torPath = Resolve-Tor }
                if (-not $torPath) {
                    $lastError = 'tor binary not found; cannot restart the cfw-managed Tor process'
                    Write-Step -Kind 'fail' -Text 'Cannot restart Tor' -Detail $lastError -Indent 4
                    Write-Hint -Text 'Install Tor or set CFW_TOR, then retry "cfw tor rotate".' -Indent 4
                    Write-TorAttemptLog ('rotate: attempt {0} failed, {1}' -f $attempt, $lastError)
                    break
                }
                Write-Step -Kind 'info' -Text ('Restarting the cfw-managed Tor process (pid {0})' -f $managedPid) -Indent 4
                $restart = Restart-TorManaged -OldProcessId $managedPid -TorPath $torPath -SocksPort $socksPort -ControlPort $controlPort
                if ($restart.Ok) {
                    $managedPid = [int]$restart.ProcessId
                    Write-Step -Kind 'ok' -Text ('Tor restarted (pid {0})' -f $managedPid) -Indent 4
                    $signalOk = $true
                    try {
                        $prefsNow = Load-Prefs
                        Save-TorPrefs -Prefs $prefsNow -Values @{ enabled = $true; socksPort = $socksPort; port = $socksPort; controlPort = $controlPort; managed = $true; pid = $managedPid }
                        Save-Prefs -Prefs $prefsNow
                    } catch {
                        Write-Step -Kind 'warn' -Text 'Restarted Tor, but could not update the saved pid in prefs' -Detail $_.Exception.Message -Indent 4
                    }
                    $state = Get-TorState -SocksPort $socksPort -ControlPort $controlPort
                } else {
                    $lastError = Get-BriefText -Text $restart.Error -MaxLength 60
                    if (-not $lastError) { $lastError = 'Tor restart failed' }
                    Write-Step -Kind 'fail' -Text 'Could not restart Tor' -Detail $lastError -Indent 4
                    Write-TorAttemptLog ('rotate: attempt {0} failed, restart error: {1}' -f $attempt, $lastError)
                    break
                }
            } else {
                $lastError = 'control port unavailable and Tor was not started by cfw'
                Write-Step -Kind 'fail' -Text 'Cannot request a new Tor circuit' -Detail $lastError -Indent 4
                Write-Hint -Text 'Enable Tor with "cfw tor enable" so cfw can manage the process, or enable ControlPort in your Tor config.' -Indent 4
                Write-TorAttemptLog ('rotate: attempt {0} failed, {1}' -f $attempt, $lastError)
                break
            }
        }
        Show-Pause -Seconds 3 -Label 'Waiting for a new Tor circuit' -Indent 4
        $after = Get-EgressProbe -Port $socksPort -Tor -Silent -Indent 4
        if ($after.Ok -and $after.Ip -and ($after.Ip -ne $before.Ip)) {
            $rotated = $true
            $rotatedAttempt = $attempt
            $lastIp = $after.Ip
            Write-Step -Kind 'ok' -Text ('Rotated on attempt {0}. New Tor egress IP {1}' -f $attempt, $after.Ip) -Indent 4
            Write-TorAttemptLog ('rotate: attempt {0} ok, {1} -> {2}' -f $attempt, $before.Ip, $after.Ip)
            break
        }
        if ($after.Ok) {
            $lastIp = $after.Ip
            $lastError = 'egress IP did not change'
            Write-Step -Kind 'warn' -Text ('Attempt {0} did not change the Tor egress IP (still {1})' -f $attempt, $after.Ip) -Indent 4
        } else {
            $lastError = Get-BriefText -Text $after.Error -MaxLength 60
            if (-not $lastError) { $lastError = 'egress probe failed' }
            Write-Step -Kind 'warn' -Text ('Attempt {0} could not verify a new egress IP' -f $attempt) -Detail $lastError -Indent 4
        }
        Write-TorAttemptLog ('rotate: attempt {0} failed, {1}' -f $attempt, $lastError)
        if ($attempt -lt $maxAttempts) {
            Show-Pause -Seconds 8 -Label 'Backing off before next attempt' -Indent 4
        }
    }

    $rows = New-Object 'System.Collections.Generic.List[object]'
    $rows.Add('')
    if ($rotated) {
        $rows.Add((New-KeyValueRow -Label 'Result' -Value @(
            @{ Text = 'rotated'; Color = 'Green' },
            @{ Text = (' · attempt {0} of {1} · ' -f $rotatedAttempt, $maxAttempts); Color = 'DarkGray' },
            @{ Text = $before.Ip; Color = 'White' },
            @{ Text = ' -> '; Color = 'DarkGray' },
            @{ Text = $lastIp; Color = 'Green' }
        )))
    } else {
        $rows.Add((New-KeyValueRow -Label 'Result' -Value @(
            @{ Text = 'failed'; Color = 'Red' },
            @{ Text = (' · ' + $lastError); Color = 'DarkGray' }
        )))
    }
    $rows.Add((New-KeyValueRow -Label 'Via' -Value ('socks5h://127.0.0.1:{0}' -f $socksPort)))
    $rows.Add((New-KeyValueRow -Label 'Attempt log' -Value (Format-CompactPath $TorAttemptLog)))
    if ($rotated) {
        $rows.Add((New-KeyValueRow -Label 'Next' -Value 'Restart the engine manually so it uses the new circuit.'))
    } else {
        $rows.Add((New-KeyValueRow -Label 'Next' -Value 'Run "cfw tor status", then retry "cfw tor rotate".'))
    }
    $rows.Add('')
    Write-Host ''
    if ($rotated) {
        Write-Box -Title 'tor rotation complete' -Rows $rows
        Write-Host ''
        return 0
    }
    Write-Box -Title 'tor rotation failed' -BorderColor 'Red' -TitleColor 'Red' -Rows $rows
    Write-Host ''
    return 1
}

function Invoke-Rotate {
    Write-CommandHeader -Name 'rotate' -Subtitle 'Rotate WARP identity, then purge the free OpenCode identity'
    $openCode = Resolve-OpenCode
    if (-not $openCode -and -not (Test-Path -LiteralPath $EngineHome -PathType Container)) {
        if (Invoke-OpenCodeInstallPrompt) { $openCode = Resolve-OpenCode }
        if (-not $openCode) { Write-Step -Kind 'warn' -Text 'OpenCode not available; identity purge will skip missing engine files' }
    }
    $warp = Resolve-WarpCli
    if (-not $warp) {
        if (Invoke-WarpInstallPrompt) { $warp = Resolve-WarpCli } else { return 1 }
        if (-not $warp) { return 1 }
    }
    $port = [int]$script:Config.port
    $maxAttempts = [int]$script:Config.maxAttempts
    $prefs = Load-Prefs

    # Managed registrations are never rotated
    $reg = Get-WarpRegistration -WarpCli $warp
    if ($reg.Raw -match '(?i)managed|mdm|organization') {
        $refuseRows = @(
            '',
            @(
                @{ Text = '  ✗ '; Color = 'Red' },
                @{ Text = 'Managed registration detected.'; Color = 'Red' }
            ),
            '  This device is managed by an MDM or organization policy.',
            '  cfw only rotates personal/free WARP registrations.',
            '',
            @(
                @{ Text = '  Check manually: '; Color = 'DarkGray' },
                @{ Text = 'warp-cli registration show'; Color = 'Cyan' }
            ),
            ''
        )
        Write-Box -Title 'rotation refused' -BorderColor 'Red' -TitleColor 'Red' -Rows $refuseRows
        Write-Host ''
        return 1
    }

    $before = @{ Ok = $false; Ip = ''; Warp = '' }
    if (Test-TcpPort -HostName '127.0.0.1' -Port $port -TimeoutMs 400) {
        $before = Get-EgressProbe -Port $port -Silent
    }
    if ($before.Ok) {
        Write-Step -Kind 'ok' -Text ('Current egress IP {0} (warp {1})' -f $before.Ip, $before.Warp)
    } else {
        Write-Step -Kind 'info' -Text 'Current egress IP unavailable (proxy not connected yet)'
    }

    $rotated = $false
    $rotatedAttempt = 0
    $lastIp = ''
    $lastError = ''

    for ($attempt = 1; $attempt -le $maxAttempts; $attempt++) {
        Write-AttemptHeader -Attempt $attempt -Total $maxAttempts
        $prepOk = $true

        $r = Invoke-WarpRun -WarpCli $warp -Arguments @('disconnect') -Label 'Disconnecting WARP' -ShowProgress -Indent 4
        if ($r.ExitCode -ne 0) {
            Write-Step -Kind 'warn' -Text 'Disconnect returned an error (continuing)' -Detail $r.Output -Indent 4
        } else {
            Write-Step -Kind 'ok' -Text 'Disconnected' -Indent 4
        }

        $r = Invoke-WarpRun -WarpCli $warp -Arguments @('registration', 'delete') -Label 'Deleting WARP registration' -ShowProgress -Indent 4
        if ($r.ExitCode -ne 0) {
            Write-Step -Kind 'warn' -Text 'Registration delete returned an error (continuing)' -Detail $r.Output -Indent 4
        } else {
            Write-Step -Kind 'ok' -Text 'Registration deleted' -Indent 4
        }

        $r = Invoke-WarpRun -WarpCli $warp -Arguments @('registration', 'new') -Label 'Creating new WARP registration' -ShowProgress -Indent 4 -TimeoutSec 25
        if ($r.ExitCode -ne 0) {
            Write-Step -Kind 'fail' -Text 'Could not create a new WARP registration' -Detail $r.Output -Indent 4
            $prepOk = $false
        } else {
            Write-Step -Kind 'ok' -Text 'New registration created' -Indent 4
        }

        $after = @{ Ok = $false; Ip = ''; Warp = ''; Error = '' }
        if ($prepOk) {
            $proxyOk = Connect-WarpProxy -WarpCli $warp -Port $port -ShowProgress -Indent 4
            if ($proxyOk) {
                $listening = Wait-Spinner -Label ('Waiting for proxy listener on 127.0.0.1:{0}' -f $port) -DoneLabel ('Proxy listening on 127.0.0.1:{0}' -f $port) -TimeoutSec 8 -PollMs 250 -Indent 4 -Condition { Test-TcpPort -HostName '127.0.0.1' -Port $port -TimeoutMs 300 }
                if ($listening) {
                    $after = Get-EgressProbe -Port $port -Silent -Indent 4
                } else {
                    $after = @{ Ok = $false; Ip = ''; Warp = ''; Error = ('proxy listener not up on 127.0.0.1:{0}' -f $port) }
                }
            } else {
                $prepOk = $false
            }
        }

        if ($prepOk -and $after.Ok -and ($after.Ip -ne $before.Ip)) {
            $rotated = $true
            $rotatedAttempt = $attempt
            $lastIp = $after.Ip
            Write-Step -Kind 'ok' -Text ('Rotated on attempt {0}. New egress IP {1} (warp {2})' -f $attempt, $after.Ip, $after.Warp) -Indent 4
            break
        }

        if ($after.Ok) {
            $lastIp = $after.Ip
            $lastError = 'egress IP did not change'
            Write-Step -Kind 'warn' -Text ('Attempt {0} did not change the egress IP (still {1})' -f $attempt, $after.Ip) -Indent 4
        } else {
            if ($prepOk) {
                Write-Step -Kind 'warn' -Text ('Attempt {0} could not verify a new egress IP' -f $attempt) -Detail $after.Error -Indent 4
            } else {
                Write-Step -Kind 'warn' -Text ('Attempt {0} failed before reconnecting' -f $attempt) -Indent 4
            }
            $lastError = Get-BriefText -Text $after.Error -MaxLength 48
            if (-not $lastError) { $lastError = 'egress probe failed' }
        }
        if ($attempt -lt $maxAttempts) {
            Show-Pause -Seconds (2 * $attempt) -Label 'Backing off before next attempt' -Indent 4
        }
    }

    # --- Tor rotation (if Tor is installed and running) ---
    $torRotated = $false
    $torFromIp = ''
    $torToIp = ''
    $torAttempt = 0
    $torLastError = ''
    $torVia = ''
    $torSkipped = $false

    $torPathCheck = Resolve-Tor
    if (-not $torPathCheck) {
        $torSkipped = $true
        $torLastError = 'Tor is not installed; skipping Tor rotation'
    } else {
        try {
            $tports = Get-TorPorts -Prefs $prefs
        } catch {
            $torSkipped = $true
            $torLastError = $_.Exception.Message
        }
        if (-not $torSkipped) {
            $tsaved = $tports.Saved
            $tsocks = [int]$tports.SocksPort
            $tcontrol = [int]$tports.ControlPort
            $tstate = Get-TorState -SocksPort $tsocks -ControlPort $tcontrol
            if (-not $tstate.SocksListening) {
                $torSkipped = $true
                $torLastError = ('Tor is not listening on 127.0.0.1:{0}; run "cfw tor enable" first' -f $tsocks)
            } else {
                $tbefore = Get-EgressProbe -Port $tsocks -Tor
                if (-not $tbefore.Ok) {
                    $torSkipped = $true
                    $torLastError = 'Current Tor egress probe failed; skipping Tor rotation'
                } else {
                    $torFromIp = $tbefore.Ip
                    $torVia = ('socks5h://127.0.0.1:{0}' -f $tsocks)
                    $tmaxAttempts = [int]$script:Config.maxAttempts
                    if ($tmaxAttempts -lt 1) { $tmaxAttempts = 1 }
                    if ($tmaxAttempts -gt 3) { $tmaxAttempts = 3 }

                    $tmanaged = [bool]($tsaved.managed -and $tsaved.pid -gt 0 -and (Test-TorProcess -ProcessId ([int]$tsaved.pid)))
                    $tmanagedPid = 0
                    if ($tmanaged) { $tmanagedPid = [int]$tsaved.pid }
                    $ttorPath = $null

                    for ($tattempt = 1; $tattempt -le $tmaxAttempts; $tattempt++) {
                        Write-AttemptHeader -Attempt $tattempt -Total $tmaxAttempts -Indent 4
                        $tsigOk = $false
                        if ($tstate.ControlListening) {
                            $tsig = Send-TorNewNym -ControlPort $tcontrol
                            if ($tsig.Ok) {
                                Write-Step -Kind 'ok' -Text 'Sent NEWNYM on the Tor control port' -Indent 8
                                $tsigOk = $true
                            } else {
                                Write-Step -Kind 'warn' -Text 'Control port NEWNYM failed' -Detail $tsig.Error -Indent 8
                            }
                        } else {
                            Write-Step -Kind 'warn' -Text ('Tor control port 127.0.0.1:{0} is not listening' -f $tcontrol) -Indent 8
                        }
                        if (-not $tsigOk) {
                            if ($tmanaged) {
                                if (-not $ttorPath) { $ttorPath = Resolve-Tor }
                                if (-not $ttorPath) {
                                    $torLastError = 'tor binary not found; cannot restart the cfw-managed Tor process'
                                    Write-Step -Kind 'fail' -Text 'Cannot restart Tor' -Detail $torLastError -Indent 8
                                    break
                                }
                                Write-Step -Kind 'info' -Text ('Restarting the cfw-managed Tor process (pid {0})' -f $tmanagedPid) -Indent 8
                                $trestart = Restart-TorManaged -OldProcessId $tmanagedPid -TorPath $ttorPath -SocksPort $tsocks -ControlPort $tcontrol
                                if ($trestart.Ok) {
                                    $tmanagedPid = [int]$trestart.ProcessId
                                    Write-Step -Kind 'ok' -Text ('Tor restarted (pid {0})' -f $tmanagedPid) -Indent 8
                                    $tsigOk = $true
                                    try {
                                        $tprefsNow = Load-Prefs
                                        Save-TorPrefs -Prefs $tprefsNow -Values @{ enabled = $true; socksPort = $tsocks; port = $tsocks; controlPort = $tcontrol; managed = $true; pid = $tmanagedPid }
                                        Save-Prefs -Prefs $tprefsNow
                                    } catch {
                                        Write-Step -Kind 'warn' -Text 'Restarted Tor, but could not update the saved pid in prefs' -Detail $_.Exception.Message -Indent 8
                                    }
                                    $tstate = Get-TorState -SocksPort $tsocks -ControlPort $tcontrol
                                } else {
                                    $torLastError = Get-BriefText -Text $trestart.Error -MaxLength 60
                                    if (-not $torLastError) { $torLastError = 'Tor restart failed' }
                                    Write-Step -Kind 'fail' -Text 'Could not restart Tor' -Detail $torLastError -Indent 8
                                    break
                                }
                            } else {
                                $torLastError = 'control port unavailable and Tor was not started by cfw'
                                Write-Step -Kind 'fail' -Text 'Cannot request a new Tor circuit' -Detail $torLastError -Indent 8
                                break
                            }
                        }
                        Show-Pause -Seconds 3 -Label 'Waiting for a new Tor circuit' -Indent 8
                        $tafter = Get-EgressProbe -Port $tsocks -Tor -Silent -Indent 8
                        if ($tafter.Ok -and $tafter.Ip -and ($tafter.Ip -ne $torFromIp)) {
                            $torRotated = $true
                            $torAttempt = $tattempt
                            $torToIp = $tafter.Ip
                            Write-Step -Kind 'ok' -Text ('Rotated on attempt {0}. New Tor egress IP {1}' -f $tattempt, $tafter.Ip) -Indent 8
                            break
                        }
                        if ($tafter.Ok) {
                            $torToIp = $tafter.Ip
                            $torLastError = 'egress IP did not change'
                            Write-Step -Kind 'warn' -Text ('Attempt {0} did not change the Tor egress IP (still {1})' -f $tattempt, $tafter.Ip) -Indent 8
                        } else {
                            $torLastError = Get-BriefText -Text $tafter.Error -MaxLength 60
                            if (-not $torLastError) { $torLastError = 'egress probe failed' }
                            Write-Step -Kind 'warn' -Text ('Attempt {0} could not verify a new Tor egress IP' -f $tattempt) -Detail $torLastError -Indent 8
                        }
                        if ($tattempt -lt $tmaxAttempts) {
                            Show-Pause -Seconds 8 -Label 'Backing off before next attempt' -Indent 8
                        }
                    }
                }
            }
        }
    }

    Write-Host ''
    Write-SectionLabel 'Free identity purge'
    Write-Host ''
    $purge = Invoke-FreeIdentityPurge
    Write-PurgeSteps -Purge $purge -Indent 2
    $purgeOk = Test-PurgeSuccess -Purge $purge

    $rows = New-Object 'System.Collections.Generic.List[object]'
    $rows.Add('')
    $resultLabel = 'rotated'
    $resultColor = 'Green'
    $resultDetail = ''
    if (-not $rotated) {
        $resultLabel = ('failed after {0} attempts' -f $maxAttempts)
        $resultColor = 'Red'
        $resultDetail = (' · ' + $lastError)
    } elseif ($torRotated) {
        $resultDetail = (' · attempt {0} of {1} · warp {2} -> {3}' -f $rotatedAttempt, $maxAttempts, $fromIp, $lastIp) + ' · tor ' + $torFromIp + ' -> ' + $torToIp
    } elseif ($torSkipped) {
        $fromIp = 'unknown'
        if ($before.Ok) { $fromIp = $before.Ip }
        $resultDetail = (' · attempt {0} of {1} · warp {2} -> {3}' -f $rotatedAttempt, $maxAttempts, $fromIp, $lastIp) + ' · tor skipped (' + $torLastError + ')'
    } else {
        $fromIp = 'unknown'
        if ($before.Ok) { $fromIp = $before.Ip }
        $resultDetail = (' · attempt {0} of {1} · warp {2} -> {3} · tor failed (' + $torLastError + ')' -f $rotatedAttempt, $maxAttempts, $fromIp, $lastIp)
    }
    $rows.Add((New-KeyValueRow -Label 'Result' -Value @(
        @{ Text = $resultLabel; Color = $resultColor },
        @{ Text = $resultDetail; Color = 'DarkGray' }
    )))
    $rows.Add((New-KeyValueRow -Label 'Via (warp)' -Value ('socks5h://127.0.0.1:{0}' -f $port)))
    if (-not $torSkipped) {
        $rows.Add((New-KeyValueRow -Label 'Via (tor)' -Value $torVia))
        $rows.Add((New-KeyValueRow -Label 'Tor attempt' -Value @(
            @{ Text = ($torAttempt); Color = if ($torRotated) { 'Green' } else { 'Yellow' } },
            @{ Text = (' of ' + $maxAttempts); Color = 'DarkGray' }
        )))
    }
    if ($purge.DbStatus -eq 'purged') {
        $dbText = 'purged {0} credential, {1} account, {2} control rows' -f $purge.Credentials, $purge.Accounts, $purge.ControlAccounts
        $rows.Add((New-KeyValueRow -Label 'Identity' -Value @(@{ Text = $dbText; Color = 'Green' })))
    } elseif ($purgeOk) {
        $rows.Add((New-KeyValueRow -Label 'Identity' -Value @(@{ Text = 'no free identity rows found'; Color = 'Gray' })))
    } else {
        $rows.Add((New-KeyValueRow -Label 'Identity' -Value @(@{ Text = 'purge incomplete'; Color = 'Yellow' })))
    }
    $rows.Add((New-KeyValueRow -Label 'Backups' -Value (Format-CompactPath $BackupDir)))
    if ($rotated -and $purgeOk) {
        $rows.Add((New-KeyValueRow -Label 'Next' -Value 'Restart the engine to use the new identity.'))
    } elseif (-not $rotated) {
        $rows.Add((New-KeyValueRow -Label 'Next' -Value 'Run cfw status, then retry cfw rotate.'))
    } else {
        $rows.Add((New-KeyValueRow -Label 'Next' -Value 'Fix the purge issue above, then run cfw clear-identity.'))
    }
    $rows.Add('')
    Write-Host ''
    if ($rotated -and $purgeOk) {
        Write-Box -Title 'rotation complete' -Rows $rows
    } elseif ($rotated) {
        Write-Box -Title 'rotated, purge incomplete' -BorderColor 'Yellow' -TitleColor 'Yellow' -Rows $rows
    } else {
        Write-Box -Title 'rotation failed' -BorderColor 'Red' -TitleColor 'Red' -Rows $rows
    }
    Write-Host ''
    if ($rotated -and $purgeOk) { return 0 }
    return 1
}

function Invoke-ClearIdentity {
    Write-CommandHeader -Name 'clear-identity' -Subtitle 'Purge the free OpenCode identity (auth.json + opencode.db)'
    $openCode = Resolve-OpenCode
    if (-not $openCode -and -not (Test-Path -LiteralPath $EngineHome -PathType Container)) {
        if (Invoke-OpenCodeInstallPrompt) { $openCode = Resolve-OpenCode }
        if (-not $openCode) { Write-Step -Kind 'warn' -Text 'OpenCode not available; identity purge will skip missing engine files' }
    }
    $purge = Invoke-FreeIdentityPurge
    Write-PurgeSteps -Purge $purge -Indent 2
    $ok = Test-PurgeSuccess -Purge $purge
    $rows = @(
        '',
        (New-KeyValueRow -Label 'Engine DB' -Value (Format-CompactPath $DbFile)),
        (New-KeyValueRow -Label 'Backups' -Value (Format-CompactPath $BackupDir)),
        (New-KeyValueRow -Label 'Next' -Value 'Restart the engine to claim a fresh free identity.'),
        ''
    )
    Write-Host ''
    if ($ok) {
        Write-Box -Title 'free identity cleared' -Rows $rows
    } else {
        Write-Box -Title 'free identity purge incomplete' -BorderColor 'Yellow' -TitleColor 'Yellow' -Rows $rows
    }
    Write-Host ''
    if ($ok) { return 0 }
    return 1
}

function Get-CfwPlatformName {
    if ($script:OnWindows) { return 'Windows' }
    if ($script:OnMac) { return 'macOS' }
    if ($script:OnLinux) { return 'Linux' }
    return 'Unknown'
}

function Get-CfwVersion {
    $versionFile = Join-Path $PSScriptRoot 'VERSION'
    if (Test-Path -LiteralPath $versionFile -PathType Leaf) {
        $versionText = (Get-Content -LiteralPath $versionFile -Raw).Trim()
        if ($versionText) { return $versionText }
    }
    return '1.4.0'
}

function Get-ConfigDefaults {
    return [ordered]@{
        port = 40000
        probeUrl = 'https://cloudflare.com/cdn-cgi/trace'
        maxAttempts = 3
        timeoutSeconds = 8
        torSocksPort = 9050
        torControlPort = 9051
    }
}

function Save-CfwConfig {
    param($Config)
    if (-not (Test-Path -LiteralPath $DataDir -PathType Container)) {
        $null = New-Item -ItemType Directory -Path $DataDir -Force
    }
    $json = $Config | ConvertTo-Json -Depth 5
    [System.IO.File]::WriteAllText($ConfigFile, ($json + [Environment]::NewLine), (New-Object System.Text.UTF8Encoding($false)))
}

function Invoke-CfwVersion {
    [Console]::Out.WriteLine(('cfw {0}' -f (Get-CfwVersion)))
    [Console]::Out.WriteLine(('Platform: {0}' -f (Get-CfwPlatformName)))
    [Console]::Out.WriteLine(('PowerShell: {0}' -f $PSVersionTable.PSVersion.ToString()))
    return 0
}

function Invoke-StatusJson {
    $warp = Resolve-WarpCli
    $warpVersion = 'unknown'
    $state = 'Unknown'
    $network = ''
    if ($warp) {
        $versionResult = Invoke-External -FilePath $warp -Arguments @('--version') -TimeoutSec 8
        if ($versionResult.StdOut) {
            $candidate = @($versionResult.StdOut -split "\r?\n" | Where-Object { $_.Trim() } | Select-Object -First 1)
            if ($candidate.Count -gt 0) { $warpVersion = ($candidate[0].Trim() -replace '^(?i)warp-cli\s+', '') }
        }
        $statusResult = Invoke-External -FilePath $warp -Arguments @('status') -TimeoutSec 10
        $state = ConvertTo-WarpState -Text $statusResult.Output
        if ($statusResult.Output -match '(?im)^\s*Network:\s*(.+?)\s*$') { $network = $Matches[1] }
    }
    $prefs = Load-Prefs
    $port = [int]$script:Config.port
    $parsedPrefsPort = 0
    if ($prefs.port -and [int]::TryParse([string]$prefs.port, [ref]$parsedPrefsPort) -and $parsedPrefsPort -gt 0 -and $parsedPrefsPort -lt 65536) { $port = $parsedPrefsPort }
    if ($script:PortFlagSet) { $port = [int]$script:Config.port }
    $listening = Test-TcpPort -HostName '127.0.0.1' -Port $port -TimeoutMs 400
    $egressIp = ''
    $warpOn = ''
    if ($listening) {
        $curl = Resolve-Curl
        if ($curl) {
            $curlResult = Invoke-External -FilePath $curl -Arguments @('-s', '--max-time', [string]$script:Config.timeoutSeconds, '--connect-timeout', '3', '--socks5-hostname', ('127.0.0.1:{0}' -f $port), [string]$script:Config.probeUrl) -TimeoutSec ([int]$script:Config.timeoutSeconds + 3)
            foreach ($line in ($curlResult.StdOut -split "\r?\n")) {
                if ($line -match '^ip=(.+)$') { $egressIp = $Matches[1].Trim() }
                elseif ($line -match '^warp=(.+)$') { $warpOn = $Matches[1].Trim() }
            }
        }
    }
    $dbSize = $null
    if (Test-Path -LiteralPath $DbFile -PathType Leaf) { try { $dbSize = [long](Get-Item -LiteralPath $DbFile).Length } catch { } }
    $backupCount = 0
    if (Test-Path -LiteralPath $BackupDir -PathType Container) { try { $backupCount = @(Get-ChildItem -LiteralPath $BackupDir -Force -ErrorAction SilentlyContinue).Count } catch { } }
    $tor = Resolve-Tor
    $torVersion = ''
    $torState = @{ Running = $false; SocksListening = $false; ControlListening = $false }
    $torProbe = @{ Ok = $false; Ip = ''; Warp = ''; Error = '' }
    $torPorts = Get-TorPorts -Prefs $prefs
    $torPrefs = Get-TorPrefs -Prefs $prefs
    if ($tor) {
        $torVersion = Get-TorVersion -TorPath $tor
        $torState = Get-TorState -SocksPort ([int]$torPorts.SocksPort) -ControlPort ([int]$torPorts.ControlPort)
        if ($torState.SocksListening) {
            $torCurl = Resolve-Curl
            if ($torCurl) {
                $torCurlResult = Invoke-External -FilePath $torCurl -Arguments @('-s', '--max-time', [string]$script:Config.timeoutSeconds, '--connect-timeout', '3', '--socks5-hostname', ('127.0.0.1:{0}' -f $torPorts.SocksPort), [string]$script:Config.probeUrl) -TimeoutSec ([int]$script:Config.timeoutSeconds + 3)
                foreach ($torLine in ($torCurlResult.StdOut -split "\r?\n")) {
                    if ($torLine -match '^ip=(.+)$') { $torProbe.Ip = $Matches[1].Trim() }
                    elseif ($torLine -match '^warp=(.+)$') { $torProbe.Warp = $Matches[1].Trim() }
                }
                if ($torProbe.Ip) { $torProbe.Ok = $true }
            }
        }
    }
    $nextCommand = 'cfw enable'
    $nextReason = 'connect WARP and route through the proxy'
    if ($warp -and $state -eq 'Connected' -and [bool]$prefs.enabled) { $nextCommand = 'cfw rotate'; $nextReason = 'switch to a fresh WARP egress identity' }
    elseif ($tor -and $torState.Running -and [bool]$torPrefs.enabled) { $nextCommand = 'cfw tor rotate'; $nextReason = 'switch to a new Tor circuit' }
    elseif ($warp -and $state -eq 'Connected') { $nextCommand = 'cfw enable'; $nextReason = 'mark egress enabled in prefs' }
    elseif ($tor -and $torState.Running) { $nextCommand = 'cfw tor enable'; $nextReason = 'mark Tor egress enabled in prefs' }
    elseif (-not $warp -and $tor) { $nextCommand = 'cfw tor enable'; $nextReason = 'start Tor and route through SOCKS5' }
    $data = [ordered]@{
        warpCli = $warp
        warpVersion = $warpVersion
        warpState = $state
        network = $network
        proxy = ('socks5h://127.0.0.1:{0}' -f $port)
        listener = [bool]$listening
        egressIp = $egressIp
        warpOn = $warpOn
        prefsEnabled = [bool]$prefs.enabled
        prefsPort = $port
        prefsFile = $PrefsFile
        engineDb = $DbFile
        engineDbSizeBytes = $dbSize
        engineHome = $EngineHome
        backupsCount = $backupCount
        backupsDir = $BackupDir
        torInstalled = [bool]$tor
        torRunning = [bool]$torState.Running
        torEgressIp = $torProbe.Ip
        torSocksPort = [int]$torPorts.SocksPort
        torControlPort = [int]$torPorts.ControlPort
        torEnabled = [bool]$torPrefs.enabled
        tor = [ordered]@{
            installed = [bool]$tor
            binary = $tor
            version = $torVersion
            running = [bool]$torState.Running
            socksListening = [bool]$torState.SocksListening
            controlListening = [bool]$torState.ControlListening
            socksPort = [int]$torPorts.SocksPort
            controlPort = [int]$torPorts.ControlPort
            egressIp = $torProbe.Ip
            exitWarp = $torProbe.Warp
            enabled = [bool]$torPrefs.enabled
            managed = [bool]$torPrefs.managed
            pid = [int]$torPrefs.pid
        }
        next = [ordered]@{ command = $nextCommand; reason = $nextReason }
    }
    [Console]::Out.WriteLine(($data | ConvertTo-Json -Depth 8 -Compress))
    return 0
}

function Invoke-CfwDoctor {
    $okCount = 0
    $warningCount = 0
    $failureCount = 0
    $warp = Resolve-WarpCli
    if ($warp) {
        $warpVersion = 'unknown'
        $versionResult = Invoke-External -FilePath $warp -Arguments @('--version') -TimeoutSec 8
        if ($versionResult.StdOut) { $warpVersion = Get-BriefText -Text $versionResult.StdOut -MaxLength 60 }
        Write-Step -Kind 'ok' -Text 'WARP installed' -Detail ('{0} · {1}' -f (Format-CompactPath $warp), $warpVersion)
        $okCount++
    } else {
        Write-Step -Kind 'fail' -Text 'WARP CLI not found'
        $failureCount++
    }
    $tor = Resolve-Tor
    if ($tor) {
        $torVersion = Get-TorVersion -TorPath $tor
        Write-Step -Kind 'ok' -Text 'Tor installed' -Detail ('{0} · {1}' -f (Format-CompactPath $tor), $torVersion)
        $okCount++
        $torPrefsForDoctor = Load-Prefs
        $torPortsForDoctor = Get-TorPorts -Prefs $torPrefsForDoctor
        $torStateForDoctor = Get-TorState -SocksPort ([int]$torPortsForDoctor.SocksPort) -ControlPort ([int]$torPortsForDoctor.ControlPort)
        if ($torStateForDoctor.SocksListening) {
            Write-Step -Kind 'ok' -Text ('Tor SOCKS5 listener is up on 127.0.0.1:{0}' -f $torPortsForDoctor.SocksPort)
            $okCount++
        } else {
            Write-Step -Kind 'info' -Text ('Tor SOCKS5 listener is not running on 127.0.0.1:{0}' -f $torPortsForDoctor.SocksPort)
            $okCount++
        }
    } else {
        Write-Step -Kind 'info' -Text 'Tor not found (optional, install from torproject.org)'
        $okCount++
    }
    $openCode = Resolve-OpenCode
    if ($openCode) {
        $openCodeVersion = 'unknown'
        try {
            $openCodeVersionOutput = @(& $openCode --version 2>&1)
            if ($openCodeVersionOutput.Count -gt 0) { $openCodeVersion = Get-BriefText -Text ($openCodeVersionOutput -join "`n") -MaxLength 60 }
        } catch { }
        Write-Step -Kind 'ok' -Text 'OpenCode installed' -Detail ('{0} · {1}' -f (Format-CompactPath $openCode), $openCodeVersion)
        $okCount++
    } else {
        Write-Step -Kind 'warn' -Text 'OpenCode not found'
        $warningCount++
    }
    if ($PSVersionTable.PSVersion -ge [version]'5.1') {
        Write-Step -Kind 'ok' -Text ('PowerShell {0} on {1}' -f $PSVersionTable.PSVersion, (Get-CfwPlatformName))
        $okCount++
    } else {
        Write-Step -Kind 'warn' -Text ('PowerShell {0} on {1}, version 5.1+ is required' -f $PSVersionTable.PSVersion, (Get-CfwPlatformName))
        $warningCount++
    }
    $curl = Resolve-Curl
    if ($curl) { Write-Step -Kind 'ok' -Text 'curl available' -Detail (Format-CompactPath $curl); $okCount++ }
    else { Write-Step -Kind 'fail' -Text 'curl not found'; $failureCount++ }
    $python = Find-Python
    if ($python) { Write-Step -Kind 'ok' -Text 'Python available' -Detail (Format-CompactPath $python); $okCount++ }
    else { Write-Step -Kind 'warn' -Text 'Python not found'; $warningCount++ }
    $dirExists = Test-Path -LiteralPath $DataDir -PathType Container
    $writable = $false
    if ($dirExists) {
        $probePath = Join-Path $DataDir ('.cfw-doctor-' + [Guid]::NewGuid().ToString('N'))
        try {
            $stream = [System.IO.File]::Open($probePath, [System.IO.FileMode]::CreateNew, [System.IO.FileAccess]::Write, [System.IO.FileShare]::None)
            $stream.Dispose()
            Remove-Item -LiteralPath $probePath -Force
            $writable = $true
        } catch { try { Remove-Item -LiteralPath $probePath -Force -ErrorAction SilentlyContinue } catch { } }
    }
    if ($dirExists -and $writable) { Write-Step -Kind 'ok' -Text 'cfw data directory exists and is writable' -Detail (Format-CompactPath $DataDir); $okCount++ }
    elseif (-not $dirExists) { Write-Step -Kind 'warn' -Text 'cfw data directory does not exist' -Detail (Format-CompactPath $DataDir); $warningCount++ }
    else { Write-Step -Kind 'warn' -Text 'cfw data directory is not writable' -Detail (Format-CompactPath $DataDir); $warningCount++ }
    if (Test-Path -LiteralPath $PrefsFile -PathType Leaf) {
        try {
            $prefsRaw = Get-Content -LiteralPath $PrefsFile -Raw
            if (-not $prefsRaw -or -not $prefsRaw.Trim()) { throw 'Prefs file is empty.' }
            $null = $prefsRaw | ConvertFrom-Json -ErrorAction Stop
            Write-Step -Kind 'ok' -Text 'prefs file contains valid JSON'
            $okCount++
        }
        catch { Write-Step -Kind 'warn' -Text 'prefs file contains invalid JSON' -Detail (Format-CompactPath $PrefsFile); $warningCount++ }
    } else { Write-Step -Kind 'info' -Text 'prefs file not created yet'; $okCount++ }
    if (Test-Path -LiteralPath $DbFile -PathType Leaf) {
        try {
            $dbStream = [System.IO.File]::Open($DbFile, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, [System.IO.FileShare]::ReadWrite)
            $dbStream.Dispose()
            $dbBytes = [long](Get-Item -LiteralPath $DbFile).Length
            Write-Step -Kind 'ok' -Text 'engine DB exists and is readable' -Detail ('{0} ({1} bytes)' -f (Format-CompactPath $DbFile), $dbBytes)
            $okCount++
        } catch { Write-Step -Kind 'warn' -Text 'engine DB exists but is not readable' -Detail (Format-CompactPath $DbFile); $warningCount++ }
    } else { Write-Step -Kind 'info' -Text 'engine DB not found'; $okCount++ }
    $port = [int]$script:Config.port
    if (Test-TcpPort -HostName '127.0.0.1' -Port $port -TimeoutMs 300) { Write-Step -Kind 'warn' -Text ('port {0} is in use' -f $port); $warningCount++ }
    else { Write-Step -Kind 'ok' -Text ('port {0} is free' -f $port); $okCount++ }
    $backupCount = 0
    if (Test-Path -LiteralPath $BackupDir -PathType Container) { $backupCount = @(Get-ChildItem -LiteralPath $BackupDir -Force -ErrorAction SilentlyContinue).Count }
    Write-Step -Kind 'info' -Text ('backups directory: {0} items' -f $backupCount) -Detail (Format-CompactPath $BackupDir)
    $okCount++
    Write-Host ('doctor: {0} ok, {1} warnings, {2} failures' -f $okCount, $warningCount, $failureCount)
    if ($failureCount -gt 0) { return 1 }
    return 0
}

function Invoke-CfwBackup {
    if (-not (Test-Path -LiteralPath $EngineHome -PathType Container)) {
        Write-Step -Kind 'fail' -Text 'Engine home is missing' -Detail (Format-CompactPath $EngineHome)
        return 1
    }
    if (-not (Test-Path -LiteralPath $BackupDir -PathType Container)) { $null = New-Item -ItemType Directory -Path $BackupDir -Force }
    $stamp = Get-Date -Format 'yyyyMMdd-HHmmss-fff'
    $folderName = 'backup-{0}' -f $stamp
    $destination = Join-Path $BackupDir $folderName
    $null = New-Item -ItemType Directory -Path $destination -Force
    $files = @()
    foreach ($source in @($AuthFile, $DbFile)) {
        if (Test-Path -LiteralPath $source -PathType Leaf) {
            $name = Split-Path -Leaf $source
            $target = Join-Path $destination $name
            Copy-Item -LiteralPath $source -Destination $target
            $files += [ordered]@{ name = $name; sizeBytes = [long](Get-Item -LiteralPath $target).Length; sourcePath = $source }
            Write-Step -Kind 'ok' -Text ('Backed up {0}' -f $name) -Detail ('{0} bytes' -f (Get-Item -LiteralPath $target).Length)
        }
    }
    $manifest = [ordered]@{ timestamp = (Get-Date).ToString('o'); files = @($files) }
    [System.IO.File]::WriteAllText((Join-Path $destination 'manifest.json'), ($manifest | ConvertTo-Json -Depth 6), (New-Object System.Text.UTF8Encoding($false)))
    Write-Step -Kind 'info' -Text ('Backup folder: {0}' -f (Format-CompactPath $destination))
    return 0
}

function Invoke-CfwRestore {
    param([string]$BackupPath, [switch]$Yes)
    if (-not $BackupPath) { Write-Step -Kind 'fail' -Text 'Specify a backup folder name or path'; return 1 }
    $sourceFolder = $BackupPath
    if (-not [System.IO.Path]::IsPathRooted($sourceFolder)) { $sourceFolder = Join-Path $BackupDir $sourceFolder }
    if (-not (Test-Path -LiteralPath $sourceFolder -PathType Container)) { Write-Step -Kind 'fail' -Text 'Backup folder not found' -Detail $sourceFolder; return 1 }
    $manifestFile = Join-Path $sourceFolder 'manifest.json'
    if (-not (Test-Path -LiteralPath $manifestFile -PathType Leaf)) { Write-Step -Kind 'fail' -Text 'Backup manifest.json is missing'; return 1 }
    try { $null = Get-Content -LiteralPath $manifestFile -Raw | ConvertFrom-Json -ErrorAction Stop }
    catch { Write-Step -Kind 'fail' -Text 'Backup manifest.json is invalid'; return 1 }
    $restoreItems = @()
    foreach ($name in @('auth.json', 'opencode.db')) {
        $candidate = Join-Path $sourceFolder $name
        if (Test-Path -LiteralPath $candidate -PathType Leaf) { $restoreItems += $name }
    }
    if ($restoreItems.Count -eq 0) { Write-Step -Kind 'fail' -Text 'Backup contains no restorable auth.json or opencode.db'; return 1 }
    if (-not $Yes) {
        try { $answer = Read-Host ('Restore {0} to engine home {1}? [y/N]' -f ($restoreItems -join ', '), (Format-CompactPath $EngineHome)) }
        catch { Write-Step -Kind 'fail' -Text 'Could not read confirmation'; return 1 }
        if ($answer -notmatch '^(?i)y$') { Write-Step -Kind 'warn' -Text 'Restore declined'; return 1 }
    }
    if (-not (Test-Path -LiteralPath $EngineHome -PathType Container)) { $null = New-Item -ItemType Directory -Path $EngineHome -Force }
    foreach ($name in $restoreItems) {
        Copy-Item -LiteralPath (Join-Path $sourceFolder $name) -Destination (Join-Path $EngineHome $name) -Force
        Write-Step -Kind 'ok' -Text ('Restored {0}' -f $name) -Detail (Format-CompactPath (Join-Path $EngineHome $name))
    }
    return 0
}

function Invoke-CfwConfig {
    param([string[]]$Arguments)
    if ($Arguments.Count -gt 0 -and $Arguments[0] -eq 'set') {
        if ($Arguments.Count -lt 3) { Write-Step -Kind 'fail' -Text 'Usage: cfw config set <key> <value>'; return 1 }
        $key = $Arguments[1]
        $valueText = $Arguments[2]
        if ($key -notin @('port', 'probeUrl', 'maxAttempts', 'timeoutSeconds', 'torSocksPort', 'torControlPort')) { Write-Step -Kind 'fail' -Text ('Unknown config key: {0}' -f $key); return 1 }
        try {
            $saved = Get-ConfigDefaults
            if (Test-Path -LiteralPath $ConfigFile -PathType Leaf) {
                $loaded = Get-Content -LiteralPath $ConfigFile -Raw | ConvertFrom-Json -ErrorAction Stop
                foreach ($name in @('port', 'probeUrl', 'maxAttempts', 'timeoutSeconds', 'torSocksPort', 'torControlPort')) { if ($null -ne $loaded.PSObject.Properties[$name]) { $saved[$name] = $loaded.$name } }
            }
            if ($key -eq 'probeUrl') { $value = $valueText }
            else {
                $value = 0
                if (-not [int]::TryParse($valueText, [ref]$value) -or $value -le 0) { throw 'Value must be a positive integer.' }
                if ($key -in @('port', 'torSocksPort', 'torControlPort') -and $value -gt 65535) { throw 'Port must be between 1 and 65535.' }
                if ($key -in @('port', 'torSocksPort', 'torControlPort')) {
                    $portKeys = @('port', 'torSocksPort', 'torControlPort')
                    $effectivePorts = @{ port = [int]$script:Config.port; torSocksPort = [int]$script:Config.torSocksPort; torControlPort = [int]$script:Config.torControlPort }
                    $diskPorts = @{ port = [int]$saved.port; torSocksPort = [int]$saved.torSocksPort; torControlPort = [int]$saved.torControlPort }
                    $prefsPorts = @{ port = 0; torSocksPort = 0; torControlPort = 0 }
                    $prefsNow = Load-Prefs
                    $prefsPortValue = 0
                    if ([int]::TryParse([string]$prefsNow.port, [ref]$prefsPortValue) -and $prefsPortValue -gt 0 -and $prefsPortValue -le 65535) { $prefsPorts.port = $prefsPortValue }
                    $prefsTor = Get-TorPrefs -Prefs $prefsNow
                    if ([int]$prefsTor.socksPort -gt 0) { $prefsPorts.torSocksPort = [int]$prefsTor.socksPort }
                    if ([int]$prefsTor.controlPort -gt 0) { $prefsPorts.torControlPort = [int]$prefsTor.controlPort }
                    foreach ($otherKey in @($portKeys | Where-Object { $_ -ne $key })) {
                        $conflictPort = 0
                        foreach ($source in @($effectivePorts, $diskPorts, $prefsPorts)) {
                            if ([int]$source[$otherKey] -gt 0 -and [int]$source[$otherKey] -eq $value) { $conflictPort = [int]$source[$otherKey]; break }
                        }
                        if ($conflictPort -gt 0) {
                            $keyLabel = 'WARP proxy port'
                            if ($key -eq 'torSocksPort') { $keyLabel = 'Tor SOCKS port' }
                            elseif ($key -eq 'torControlPort') { $keyLabel = 'Tor control port' }
                            $otherLabel = 'WARP proxy port'
                            if ($otherKey -eq 'torSocksPort') { $otherLabel = 'Tor SOCKS port' }
                            elseif ($otherKey -eq 'torControlPort') { $otherLabel = 'Tor control port' }
                            throw ('{0} {1} collides with the {2} {3}.' -f $keyLabel, $value, $otherLabel, $conflictPort)
                        }
                    }
                }
            }
            $saved[$key] = $value
            Save-CfwConfig -Config $saved
            $script:Config[$key] = $value
            $script:ConfigExplicit[$key] = $true
            $envName = switch ($key) {
                'port' { 'CFW_PORT' }
                'probeUrl' { 'CFW_PROBE_URL' }
                'maxAttempts' { 'CFW_MAX_ATTEMPTS' }
                'timeoutSeconds' { 'CFW_TIMEOUT_SECONDS' }
                'torSocksPort' { 'CFW_TOR_SOCKS_PORT' }
                'torControlPort' { 'CFW_TOR_CONTROL_PORT' }
            }
            $envOverride = [Environment]::GetEnvironmentVariable($envName)
            if ($envOverride) {
                if ($key -eq 'probeUrl') { $script:Config[$key] = $envOverride }
                else { $envNumber = 0; if ([int]::TryParse($envOverride, [ref]$envNumber) -and $envNumber -gt 0) { $script:Config[$key] = $envNumber } }
            }
            if ($script:CliConfigValues -and $script:CliConfigValues.ContainsKey($key)) { $script:Config[$key] = $script:CliConfigValues[$key] }
        } catch { Write-Step -Kind 'fail' -Text 'Could not update config' -Detail $_.Exception.Message; return 1 }
    } elseif ($Arguments -contains '--init') {
        try { Save-CfwConfig -Config (Get-ConfigDefaults); Write-Step -Kind 'ok' -Text ('Wrote default config: {0}' -f (Format-CompactPath $ConfigFile)) }
        catch { Write-Step -Kind 'fail' -Text 'Could not initialize config' -Detail $_.Exception.Message; return 1 }
    } elseif ($Arguments.Count -gt 0) { Write-Step -Kind 'fail' -Text 'Usage: cfw config [--init] or cfw config set <key> <value>'; return 1 }
    [Console]::Out.WriteLine(($script:Config | ConvertTo-Json -Depth 5))
    return 0
}

function Get-CfwCompletionScript {
    return @'
Register-ArgumentCompleter -CommandName cfw,cfw.ps1,cfw.cmd -Native -ScriptBlock {
    param($wordToComplete, $commandAst, $cursorPosition)
    $commands = @('status', 'enable', 'disable', 'rotate', 'clear-identity', 'doctor', 'version', 'backup', 'restore', 'config', 'completion', 'tor', 'warp', 'opencode', 'help')
    $flags = @('--json', '--yes', '--help', '-h', '--init')
    $torSubcommands = @('status', 'enable', 'disable', 'rotate')
    $warpSubcommands = @('status', 'enable', 'disable', 'rotate')
    $opencodeSubcommands = @('start', 'stop', 'restart')
    $current = [string]$wordToComplete
    $words = @($commandAst.CommandElements | ForEach-Object { [string]$_.Extent.Text })
    $pool = $commands + $flags
    if ($words.Count -ge 2 -and $words[1] -eq 'tor') { $pool = $torSubcommands + @('--help') }
    if ($words.Count -ge 2 -and $words[1] -eq 'warp') { $pool = $warpSubcommands + @('--help') }
    if ($words.Count -ge 2 -and $words[1] -eq 'opencode') { $pool = $opencodeSubcommands + @('--help') }
    $candidates = @($pool) | Where-Object { $_ -like ($current + '*') } | Select-Object -Unique
    foreach ($candidate in $candidates) { [System.Management.Automation.CompletionResult]::new($candidate, $candidate, 'ParameterValue', $candidate) }
}
'@
}

function Invoke-CfwCompletion {
    [Console]::Out.WriteLine((Get-CfwCompletionScript))
    return 0
}

function Show-Help {
    $bannerRows = @(
        '',
        @(@{ Text = '  cfw Code Egress CLI'; Color = 'White' }),
        @(@{ Text = '  Manual egress control for Cloudflare WARP + Tor + OpenCode'; Color = 'Gray' }),
        '',
        @(
            @{ Text = '  '; Color = 'Gray' },
            @{ Text = 'status'; Color = 'Cyan' },
            @{ Text = ' · '; Color = 'DarkGray' },
            @{ Text = 'enable'; Color = 'Cyan' },
            @{ Text = ' · '; Color = 'DarkGray' },
            @{ Text = 'disable'; Color = 'Cyan' },
            @{ Text = ' · '; Color = 'DarkGray' },
            @{ Text = 'rotate'; Color = 'Cyan' },
            @{ Text = ' · '; Color = 'DarkGray' },
            @{ Text = 'clear-identity'; Color = 'Cyan' },
            @{ Text = ' · '; Color = 'DarkGray' },
            @{ Text = 'doctor'; Color = 'Cyan' }
        ),
        @(
            @{ Text = '  '; Color = 'Gray' },
            @{ Text = 'version'; Color = 'Cyan' },
            @{ Text = ' · '; Color = 'DarkGray' },
            @{ Text = 'backup'; Color = 'Cyan' },
            @{ Text = ' · '; Color = 'DarkGray' },
            @{ Text = 'restore'; Color = 'Cyan' },
            @{ Text = ' · '; Color = 'DarkGray' },
            @{ Text = 'config'; Color = 'Cyan' },
            @{ Text = ' · '; Color = 'DarkGray' },
            @{ Text = 'completion'; Color = 'Cyan' },
            @{ Text = ' · '; Color = 'DarkGray' },
            @{ Text = 'tor'; Color = 'Cyan' }
        ),
        ''
    )
    Write-Host ''
    Write-Box -Title 'cfw' -Rows $bannerRows
    Write-Host ''
    Write-SectionLabel 'Usage'
    Write-Host '    cfw <command> [options]' -ForegroundColor 'White'
    Write-Host '    cfw --help' -ForegroundColor 'White'
    Write-Host ''
    Write-SectionLabel 'Commands'
    $commands = @(
        @('status', 'Show WARP and Tor state, egress IPs, prefs, and engine DB'),
        @('enable', 'Connect WARP in proxy mode and save egress prefs'),
        @('disable', 'Mark egress disabled and show unset steps'),
        @('rotate', 'Rotate WARP identity, then purge free identity'),
        @('clear-identity', 'Purge free identity (auth.json + opencode.db)'),
        @('doctor', 'Check local dependencies and state'),
        @('version', 'Show cfw, platform, and PowerShell versions'),
        @('backup', 'Back up auth.json and opencode.db'),
        @('restore', 'Restore files from a named backup folder'),
        @('config', 'Show or edit effective configuration'),
        @('completion', 'Print PowerShell argument completion code'),
        @('tor', 'Tor subcommands: status, enable, disable, rotate'),
        @('warp', 'WARP subcommands: status, enable, disable, rotate'),
        @('opencode', 'OpenCode subcommands: start, stop, restart'),
        @('help', 'Show this help')
    )
    foreach ($item in $commands) {
        Write-Host ('    {0}' -f $item[0].PadRight(18)) -NoNewline -ForegroundColor 'Cyan'
        Write-Host $item[1] -ForegroundColor 'Gray'
    }
    Write-Host ''
    Write-SectionLabel 'Options'
    $options = @(
        @('-h, --help', 'Show this help'),
        @('--version, -v', 'Show version information'),
        @('--json', 'Print status as JSON'),
        @('--yes', 'Skip restore confirmation'),
        @('--auto', 'Accepted for compatibility; auto-rotate is manual only')
    )
    foreach ($item in $options) {
        Write-Host ('    {0}' -f $item[0].PadRight(18)) -NoNewline -ForegroundColor 'Cyan'
        Write-Host $item[1] -ForegroundColor 'Gray'
    }
    Write-Host ''
    Write-SectionLabel 'Examples'
    Write-Host '    cfw status' -ForegroundColor 'White'
    Write-Host '    cfw enable' -ForegroundColor 'White'
    Write-Host '    cfw rotate' -ForegroundColor 'White'
    Write-Host '    cfw clear-identity' -ForegroundColor 'White'
    Write-Host '    cfw status --json' -ForegroundColor 'White'
    Write-Host '    cfw doctor' -ForegroundColor 'White'
    Write-Host '    cfw backup' -ForegroundColor 'White'
    Write-Host '    cfw config --init' -ForegroundColor 'White'
    Write-Host '    cfw tor status' -ForegroundColor 'White'
    Write-Host '    cfw tor enable' -ForegroundColor 'White'
    Write-Host '    cfw tor disable' -ForegroundColor 'White'
    Write-Host '    cfw tor rotate' -ForegroundColor 'White'
    Write-Host '    cfw warp status' -ForegroundColor 'White'
    Write-Host '    cfw warp enable' -ForegroundColor 'White'
    Write-Host '    cfw warp disable' -ForegroundColor 'White'
    Write-Host '    cfw warp rotate' -ForegroundColor 'White'
    Write-Host '    cfw opencode stop' -ForegroundColor 'White'
    Write-Host '    cfw opencode start' -ForegroundColor 'White'
    Write-Host '    cfw opencode restart' -ForegroundColor 'White'
    Write-Host ''
    Write-SectionLabel 'Tor subcommands'
    $torCommands = @(
        @('tor status', 'Show Tor binary, version, on/off state, ports, and Tor egress IP'),
        @('tor enable', 'Start Tor if needed, verify egress through Tor, save prefs, print exports'),
        @('tor disable', 'Stop cfw-started Tor and mark Tor disabled in prefs'),
        @('tor rotate', 'Send NEWNYM on the control port and verify a new Tor egress IP')
    )
    foreach ($item in $torCommands) {
        Write-Host ('    {0}' -f $item[0].PadRight(18)) -NoNewline -ForegroundColor 'Cyan'
        Write-Host $item[1] -ForegroundColor 'Gray'
    }
    Write-Host ''
    Write-SectionLabel 'Warp subcommands'
    $warpCommands = @(
        @('warp status', 'Read-only WARP view: WARP registration, proxy mode, listener, egress IP, prefs, and suggested next command'),
        @('warp enable', 'Connect WARP in proxy mode, verify egress, save prefs, print exports'),
        @('warp disable', 'Mark WARP egress disabled in prefs, print unset lines'),
        @('warp rotate', 'Rotate WARP identity (registration delete/new) and purge free identity')
    )
    foreach ($item in $warpCommands) {
        Write-Host ('    {0}' -f $item[0].PadRight(18)) -NoNewline -ForegroundColor 'Cyan'
        Write-Host $item[1] -ForegroundColor 'Gray'
    }
    Write-Host ''
    Write-SectionLabel 'OpenCode subcommands'
    $opencodeCommands = @(
        @('opencode start', 'Start the OpenCode server'),
        @('opencode stop', 'Stop the running OpenCode server process'),
        @('opencode restart', 'Stop and restart the OpenCode server')
    )
    foreach ($item in $opencodeCommands) {
        Write-Host ('    {0}' -f $item[0].PadRight(18)) -NoNewline -ForegroundColor 'Cyan'
        Write-Host $item[1] -ForegroundColor 'Gray'
    }
    Write-Host ''
    Write-SectionLabel 'Notes'
    Write-Host '    Manual only: no auto-rotate or shell profile hook. WARP and OpenCode installs require confirmation.' -ForegroundColor 'DarkGray'
    Write-Host '    WARP and Tor can both be enabled. Proxy env chooses one egress per shell, no env changes are saved.' -ForegroundColor 'DarkGray'
    Write-Host '    OpenCode auto-install via npm if missing during rotate or clear-identity.' -ForegroundColor 'DarkGray'
    Write-Host '    After enable or tor enable, restart the engine manually to pick up the proxy.' -ForegroundColor 'DarkGray'
    Write-Host '    Engine DB: ~/.local/share/opencode/opencode.db' -ForegroundColor 'DarkGray'
    Write-Host ''
}

# ---------------------------------------------------------------------------
# Main
# ---------------------------------------------------------------------------

# Tests dot-source this file to load functions without running the CLI.
if ($env:CFW_LIBRARY_ONLY -eq '1') { return }

$tokens = @()
foreach ($a in $args) {
    if ($null -ne $a) { $tokens += [string]$a }
}

$command = ''
$wantHelp = $false
$wantVersion = $false
$autoFlag = $false
$jsonFlag = $false
$yesFlag = $false
$initFlag = $false
$unknown = @()
$positionals = @()
$script:PortFlagSet = $false
$script:CliConfigValues = @{}

foreach ($name in @('port', 'probeUrl', 'maxAttempts', 'timeoutSeconds', 'torSocksPort', 'torControlPort')) {
    $envName = switch ($name) {
        'port' { 'CFW_PORT' }
        'probeUrl' { 'CFW_PROBE_URL' }
        'maxAttempts' { 'CFW_MAX_ATTEMPTS' }
        'timeoutSeconds' { 'CFW_TIMEOUT_SECONDS' }
        'torSocksPort' { 'CFW_TOR_SOCKS_PORT' }
        'torControlPort' { 'CFW_TOR_CONTROL_PORT' }
    }
    $envValue = [Environment]::GetEnvironmentVariable($envName)
    if ($envValue) {
        if ($name -eq 'probeUrl') { $script:Config[$name] = $envValue; $script:ConfigExplicit[$name] = $true }
        else {
            $parsedValue = 0
            $maxAllowed = 0
            if ($name -in @('port', 'torSocksPort', 'torControlPort')) { $maxAllowed = 65535 }
            if ([int]::TryParse($envValue, [ref]$parsedValue) -and $parsedValue -gt 0 -and ($maxAllowed -eq 0 -or $parsedValue -le $maxAllowed)) {
                $script:Config[$name] = $parsedValue
                $script:ConfigExplicit[$name] = $true
            }
        }
    }
}

# Re-check Tor/WARP port collisions after environment overrides: reset colliding keys to defaults
# and drop the explicit flag so saved prefs apply again.
if ($script:Config.torSocksPort -eq $script:Config.torControlPort -or $script:Config.torSocksPort -eq $script:Config.port) {
    $script:Config.torSocksPort = 9050
    $script:ConfigExplicit.Remove('torSocksPort')
}
if ($script:Config.torControlPort -eq $script:Config.torSocksPort -or $script:Config.torControlPort -eq $script:Config.port) {
    $script:Config.torControlPort = 9051
    $script:ConfigExplicit.Remove('torControlPort')
}
if ($script:Config.port -eq $script:Config.torSocksPort -or $script:Config.port -eq $script:Config.torControlPort) {
    $script:Config.port = 40000
    $script:ConfigExplicit.Remove('port')
}

for ($tokenIndex = 0; $tokenIndex -lt $tokens.Count; $tokenIndex++) {
    $t = $tokens[$tokenIndex].Trim()
    if (-not $t) { continue }
    $lower = $t.ToLowerInvariant()
    if ($lower -in @('-h', '--help', '-help', '/?', 'help')) { $wantHelp = $true; continue }
    if ($lower -in @('--version', '-version', '-v')) { $wantVersion = $true; continue }
    if ($lower -in @('--auto', '-auto', '-a')) { $autoFlag = $true; continue }
    if ($lower -eq '--json') { $jsonFlag = $true; continue }
    if ($lower -eq '--yes') { $yesFlag = $true; continue }
    if ($lower -eq '--init') { $initFlag = $true; $positionals += '--init'; continue }
    if ($t -match '^--(port|probe-url|max-attempts|timeout-seconds|timeout)=(.*)$') {
        $optionName = $Matches[1]
        $optionValue = $Matches[2]
    } elseif ($lower -in @('--port', '--probe-url', '--max-attempts', '--timeout-seconds', '--timeout')) {
        if ($tokenIndex + 1 -ge $tokens.Count) { $unknown += $t; continue }
        $optionName = $lower.TrimStart('-')
        $tokenIndex++
        $optionValue = $tokens[$tokenIndex]
    } else { $optionName = ''; $optionValue = '' }
    if ($optionName) {
        if ($optionName -eq 'probe-url') { $script:Config.probeUrl = $optionValue; $script:CliConfigValues.probeUrl = $optionValue }
        else {
            $parsedValue = 0
            if (-not [int]::TryParse([string]$optionValue, [ref]$parsedValue) -or $parsedValue -le 0 -or ($optionName -eq 'port' -and $parsedValue -gt 65535)) { $unknown += ('{0} {1}' -f $t, $optionValue) }
            elseif ($optionName -eq 'port') { $script:Config.port = $parsedValue; $script:PortFlagSet = $true; $script:CliConfigValues.port = $parsedValue }
            elseif ($optionName -eq 'max-attempts') { $script:Config.maxAttempts = $parsedValue; $script:CliConfigValues.maxAttempts = $parsedValue }
            else { $script:Config.timeoutSeconds = $parsedValue; $script:CliConfigValues.timeoutSeconds = $parsedValue }
        }
        continue
    }
    if ($lower.StartsWith('-') -or $lower.StartsWith('/')) { $unknown += $t; continue }
    if (-not $command) { $command = $lower } else { $positionals += $t }
}

if ($tokens.Count -eq 0) {
    Show-Help
    exit 0
}
if ($wantHelp -or $command -eq 'help') {
    Show-Help
    exit 0
}
if ($wantVersion) {
    $null = Invoke-CfwVersion
    exit 0
}
if ($unknown.Count -gt 0) {
    Write-Host ''
    Write-Host '  ✗ ' -NoNewline -ForegroundColor 'Red'
    Write-Host ('Unknown argument: {0}' -f ($unknown -join ', ')) -ForegroundColor 'Red'
    Write-Host '    Run "cfw --help" to see available commands.' -ForegroundColor 'DarkGray'
    Write-Host ''
    exit 1
}
if (-not $command) {
    if ($autoFlag) { Write-AutoNote }
    Show-Help
    exit 0
}
if ($autoFlag) { Write-AutoNote }

$exitCode = 0
try {
    switch ($command) {
        'status' { $exitCode = Invoke-Status -Json:$jsonFlag }
        'enable' { $exitCode = Invoke-Enable }
        'disable' { $exitCode = Invoke-Disable }
        'rotate' { $exitCode = Invoke-Rotate }
        'clear-identity' { $exitCode = Invoke-ClearIdentity }
        'doctor' { $exitCode = Invoke-CfwDoctor }
        'version' { $exitCode = Invoke-CfwVersion }
        'backup' { $exitCode = Invoke-CfwBackup }
        'restore' {
            $restoreName = ''
            if ($positionals.Count -gt 0) { $restoreName = $positionals[0] }
            if ($positionals.Count -gt 1) { throw 'restore accepts one backup folder argument' }
            $exitCode = Invoke-CfwRestore -BackupPath $restoreName -Yes:$yesFlag
        }
        'config' { $exitCode = Invoke-CfwConfig -Arguments $positionals }
        'completion' { $exitCode = Invoke-CfwCompletion }
        'tor' {
            $torSubcommand = ''
            if ($positionals.Count -gt 0) { $torSubcommand = ([string]$positionals[0]).ToLowerInvariant() }
            if ($positionals.Count -gt 1) { throw 'tor accepts one subcommand: status, enable, disable, or rotate' }
            switch ($torSubcommand) {
                '' { $exitCode = Invoke-TorStatus }
                'status' { $exitCode = Invoke-TorStatus }
                'enable' { $exitCode = Invoke-TorEnable }
                'disable' { $exitCode = Invoke-TorDisable }
                'rotate' { $exitCode = Invoke-TorRotate }
                default {
                    Write-Host ''
                    Write-Host '  ✗ ' -NoNewline -ForegroundColor 'Red'
                    Write-Host ('Unknown tor subcommand: {0}' -f $torSubcommand) -ForegroundColor 'Red'
                    Write-Host '    Usage: cfw tor <status|enable|disable|rotate>' -ForegroundColor 'DarkGray'
                    Write-Host ''
                    $exitCode = 1
                }
            }
        }
        'warp' {
            $warpSubcommand = ''
            if ($positionals.Count -gt 0) { $warpSubcommand = ([string]$positionals[0]).ToLowerInvariant() }
            if ($positionals.Count -gt 1) { throw 'warp accepts one subcommand: status, enable, disable, or rotate' }
            switch ($warpSubcommand) {
                '' { $exitCode = Invoke-Status -Json:$jsonFlag }
                'status' { $exitCode = Invoke-Status -Json:$jsonFlag }
                'enable' { $exitCode = Invoke-Enable }
                'disable' { $exitCode = Invoke-Disable }
                'rotate' { $exitCode = Invoke-Rotate }
                default {
                    Write-Host ''
                    Write-Host '  ✗ ' -NoNewline -ForegroundColor 'Red'
                    Write-Host ('Unknown warp subcommand: {0}' -f $warpSubcommand) -ForegroundColor 'Red'
                    Write-Host '    Usage: cfw warp <status|enable|disable|rotate>' -ForegroundColor 'DarkGray'
                    Write-Host ''
                    $exitCode = 1
                }
            }
        }
        'opencode' {
            $opencodeSubcommand = ''
            if ($positionals.Count -gt 0) { $opencodeSubcommand = ([string]$positionals[0]).ToLowerInvariant() }
            if ($positionals.Count -gt 1) { throw 'opencode accepts one subcommand: start, stop, or restart' }
            switch ($opencodeSubcommand) {
                '' { $exitCode = Invoke-OpencodeRestart }
                'start' { $exitCode = Invoke-OpencodeStart }
                'stop' { $exitCode = Invoke-OpencodeStop }
                'restart' { $exitCode = Invoke-OpencodeRestart }
                default {
                    Write-Host ''
                    Write-Host '  ✗ ' -NoNewline -ForegroundColor 'Red'
                    Write-Host ('Unknown opencode subcommand: {0}' -f $opencodeSubcommand) -ForegroundColor 'Red'
                    Write-Host '    Usage: cfw opencode <start|stop|restart>' -ForegroundColor 'DarkGray'
                    Write-Host ''
                    $exitCode = 1
                }
            }
        }
        'help' { Show-Help; $exitCode = 0 }
        default {
            Write-Host ''
            Write-Host '  ✗ ' -NoNewline -ForegroundColor 'Red'
            Write-Host ('Unknown command: {0}' -f $command) -ForegroundColor 'Red'
            Write-Host '    Run "cfw --help" to see available commands.' -ForegroundColor 'DarkGray'
            Write-Host ''
            $exitCode = 1
        }
    }
} catch {
    Write-Host ''
    Write-Host '  ✗ ' -NoNewline -ForegroundColor 'Red'
    Write-Host ('Unexpected error: {0}' -f $_.Exception.Message) -ForegroundColor 'Red'
    $exitCode = 1
} finally {
    try { [Console]::ResetColor() } catch { }
}
if ($env:CFW_COMPLETION -ne '0') {
    try {
        Register-ArgumentCompleter -CommandName cfw,cfw.ps1,cfw.cmd -Native -ScriptBlock {
            param($wordToComplete, $commandAst, $cursorPosition)
            $commands = @('status', 'enable', 'disable', 'rotate', 'clear-identity', 'doctor', 'version', 'backup', 'restore', 'config', 'completion', 'tor', 'warp', 'opencode', 'help')
            $flags = @('--json', '--yes', '--help', '-h', '--init')
            $torSubcommands = @('status', 'enable', 'disable', 'rotate')
            $warpSubcommands = @('status', 'enable', 'disable', 'rotate')
            $opencodeSubcommands = @('start', 'stop', 'restart')
            $current = [string]$wordToComplete
            $words = @($commandAst.CommandElements | ForEach-Object { [string]$_.Extent.Text })
            $pool = $commands + $flags
            if ($words.Count -ge 2 -and $words[1] -eq 'tor') { $pool = $torSubcommands + @('--help') }
            if ($words.Count -ge 2 -and $words[1] -eq 'warp') { $pool = $warpSubcommands + @('--help') }
            if ($words.Count -ge 2 -and $words[1] -eq 'opencode') { $pool = $opencodeSubcommands + @('--help') }
            $candidates = @($pool) | Where-Object { $_ -like ($current + '*') } | Select-Object -Unique
            foreach ($candidate in $candidates) { [System.Management.Automation.CompletionResult]::new($candidate, $candidate, 'ParameterValue', $candidate) }
        }
    } catch { }
}
exit $exitCode
