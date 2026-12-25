<#
.SYNOPSIS
    cfw - cfw Code Egress CLI.
.DESCRIPTION
    Manual egress control for Cloudflare WARP + OpenCode on Windows, Linux, and macOS.
    Commands: status, enable, disable, rotate, clear-identity, help.
.NOTES
    Manual only: no auto-rotate, no shell profile hook. WARP install requires confirmation.
    Engine DB path defaults to ~/.local/share/opencode/opencode.db.
    Optional environment overrides: CFW_WARP_CLI, CFW_DATA_DIR, CFW_ENGINE_HOME.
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
    if ($script:OnWindows) {
        try {
            $where = (& where.exe warp-cli 2>$null | Select-Object -First 1)
            if ($where -and (Test-Path -LiteralPath $where -PathType Leaf)) { return $where }
        } catch { }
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
    $result = @{ enabled = $false; port = 40000 }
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
        [int]$Port = 40000,
        [switch]$Silent,
        [int]$Indent = 2
    )
    $curl = Resolve-Curl
    if (-not $curl) {
        if (-not $Silent) { Write-Step -Kind 'warn' -Text 'curl.exe not found; egress probe skipped' -Indent $Indent }
        return @{ Ok = $false; Ip = ''; Warp = ''; Error = 'curl.exe not found'; Raw = '' }
    }
    $curlArgs = @('-s', '--max-time', '8', '--connect-timeout', '3', '--socks5-hostname', "127.0.0.1:$Port", 'https://cloudflare.com/cdn-cgi/trace')
    $res = Invoke-ProcessWithSpinner -FilePath $curl -Arguments $curlArgs -Label 'Probing egress IP through WARP' -DoneLabel 'Egress probe' -TimeoutSec 12 -Indent $Indent -Silent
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
            Write-Step -Kind 'ok' -Text ('Egress IP {0}{1}' -f $ip, $warpLabel) -Indent $Indent
        } else {
            Write-Step -Kind 'warn' -Text 'Egress probe failed' -Detail $err -Indent $Indent
        }
    }
    return @{ Ok = [bool]$ok; Ip = $ip; Warp = $warp; Error = $err; Raw = $res.StdOut }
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

# ---------------------------------------------------------------------------
# Commands
# ---------------------------------------------------------------------------

function Invoke-Status {
    Write-CommandHeader -Name 'status' -Subtitle 'Current WARP, egress, and local state'
    $warp = Resolve-WarpCli
    if (-not $warp) {
        if (Invoke-WarpInstallPrompt) { $warp = Resolve-WarpCli } else { return 1 }
        if (-not $warp) { return 1 }
    }
    $prefs = Load-Prefs
    $port = 40000
    if ($prefs.port) {
        $parsedPort = 0
        if ([int]::TryParse([string]$prefs.port, [ref]$parsedPort) -and $parsedPort -gt 0 -and $parsedPort -lt 65536) { $port = $parsedPort }
    }

    $versionText = 'unknown'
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
    $network = ''
    if ($statusRaw -match '(?im)^\s*Network:\s*(.+?)\s*$') { $network = $Matches[1] }

    $listening = Test-TcpPort -HostName '127.0.0.1' -Port $port -TimeoutMs 400
    $probe = @{ Ok = $false; Ip = ''; Warp = ''; Error = '' }
    if ($listening) { $probe = Get-EgressProbe -Port $port -Silent }

    $stateInfo = Get-StateDisplay -State $state
    $enabled = [bool]$prefs.enabled

    $rows = New-Object 'System.Collections.Generic.List[object]'
    $rows.Add('')
    $rows.Add((New-SectionRow 'WARP ENGINE'))
    $rows.Add((New-KeyValueRow -Label 'warp-cli' -Value (Format-CompactPath $warp)))
    $rows.Add((New-KeyValueRow -Label 'version' -Value $versionText))
    $rows.Add((New-KeyValueRow -Label 'state' -Value @(
        @{ Text = ($stateInfo.Glyph + ' '); Color = $stateInfo.Color },
        @{ Text = $state; Color = $stateInfo.Color }
    )))
    if ($network) { $rows.Add((New-KeyValueRow -Label 'network' -Value $network)) }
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
    $backupCount = 0
    if (Test-Path -LiteralPath $BackupDir) {
        try { $backupCount = @(Get-ChildItem -LiteralPath $BackupDir -File -ErrorAction SilentlyContinue).Count } catch { $backupCount = 0 }
    }
    $backupLabel = 'files'
    if ($backupCount -eq 1) { $backupLabel = 'file' }
    $rows.Add((New-KeyValueRow -Label 'backups' -Value @(
        @{ Text = ('{0} {1}' -f $backupCount, $backupLabel); Color = 'White' },
        @{ Text = (' · ' + (Format-CompactPath $BackupDir)); Color = 'DarkGray' }
    )))

    $nextCommand = 'cfw enable'
    $nextWhy = 'connect WARP and route through the proxy'
    if ($state -eq 'Connected' -and $enabled) {
        $nextCommand = 'cfw rotate'
        $nextWhy = 'switch to a fresh egress identity'
    } elseif ($state -eq 'Connected') {
        $nextCommand = 'cfw enable'
        $nextWhy = 'mark egress enabled in prefs'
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
    $port = 40000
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

function Invoke-Rotate {
    Write-CommandHeader -Name 'rotate' -Subtitle 'Rotate WARP identity, then purge the free OpenCode identity'
    $warp = Resolve-WarpCli
    if (-not $warp) {
        if (Invoke-WarpInstallPrompt) { $warp = Resolve-WarpCli } else { return 1 }
        if (-not $warp) { return 1 }
    }
    $port = 40000
    $maxAttempts = 3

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

    Write-Host ''
    Write-SectionLabel 'Free identity purge'
    Write-Host ''
    $purge = Invoke-FreeIdentityPurge
    Write-PurgeSteps -Purge $purge -Indent 2
    $purgeOk = Test-PurgeSuccess -Purge $purge

    $rows = New-Object 'System.Collections.Generic.List[object]'
    $rows.Add('')
    if ($rotated) {
        $fromIp = 'unknown'
        if ($before.Ok) { $fromIp = $before.Ip }
        $rows.Add((New-KeyValueRow -Label 'Result' -Value @(
            @{ Text = 'rotated'; Color = 'Green' },
            @{ Text = (' · attempt {0} of {1} · ' -f $rotatedAttempt, $maxAttempts); Color = 'DarkGray' },
            @{ Text = $fromIp; Color = 'White' },
            @{ Text = ' -> '; Color = 'DarkGray' },
            @{ Text = $lastIp; Color = 'Green' }
        )))
    } else {
        $rows.Add((New-KeyValueRow -Label 'Result' -Value @(
            @{ Text = ('failed after {0} attempts' -f $maxAttempts); Color = 'Red' },
            @{ Text = (' · ' + $lastError); Color = 'DarkGray' }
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

function Show-Help {
    $bannerRows = @(
        '',
        @(@{ Text = '  cfw Code Egress CLI'; Color = 'White' }),
        @(@{ Text = '  Manual egress control for Cloudflare WARP + OpenCode'; Color = 'Gray' }),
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
            @{ Text = 'clear-identity'; Color = 'Cyan' }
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
        @('status', 'Show WARP state, egress IP, prefs, and engine DB'),
        @('enable', 'Connect WARP in proxy mode and save egress prefs'),
        @('disable', 'Mark egress disabled and show unset steps'),
        @('rotate', 'Rotate WARP identity, then purge free identity'),
        @('clear-identity', 'Purge free identity (auth.json + opencode.db)'),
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
    Write-Host ''
    Write-SectionLabel 'Notes'
    Write-Host '    Manual only: no auto-rotate or shell profile hook. WARP install requires confirmation.' -ForegroundColor 'DarkGray'
    Write-Host '    After enable, restart the engine manually to pick up the proxy.' -ForegroundColor 'DarkGray'
    Write-Host '    Engine DB: ~/.local/share/opencode/opencode.db' -ForegroundColor 'DarkGray'
    Write-Host ''
}

# ---------------------------------------------------------------------------
# Main
# ---------------------------------------------------------------------------

$tokens = @()
foreach ($a in $args) {
    if ($null -ne $a) { $tokens += [string]$a }
}

$command = ''
$wantHelp = $false
$autoFlag = $false
$unknown = @()

foreach ($tok in $tokens) {
    $t = $tok.Trim()
    if (-not $t) { continue }
    $lower = $t.ToLowerInvariant()
    if ($lower -in @('-h', '--help', '-help', '/?', 'help')) {
        $wantHelp = $true
        continue
    }
    if ($lower -in @('--auto', '-auto', '-a')) {
        $autoFlag = $true
        continue
    }
    if ($lower.StartsWith('-') -or $lower.StartsWith('/')) {
        $unknown += $t
        continue
    }
    if (-not $command) { $command = $lower } else { $unknown += $t }
}

if ($tokens.Count -eq 0) {
    Show-Help
    exit 0
}
if ($wantHelp -or $command -eq 'help') {
    Show-Help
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
        'status' { $exitCode = Invoke-Status }
        'enable' { $exitCode = Invoke-Enable }
        'disable' { $exitCode = Invoke-Disable }
        'rotate' { $exitCode = Invoke-Rotate }
        'clear-identity' { $exitCode = Invoke-ClearIdentity }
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
exit $exitCode
