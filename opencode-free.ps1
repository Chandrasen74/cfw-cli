[CmdletBinding()]
param(
    [Alias('h', 'help')]
    [switch]$ShowHelp,
    [Parameter(Position = 0)]
    [string]$Argument
)

$ErrorActionPreference = 'Stop'
$script:Version = '1.5.1'
$script:ProxyPort = if ($env:OC_PROXY_PORT) { $env:OC_PROXY_PORT } else { '40000' }
$script:ProxyUrl = "http://127.0.0.1:$script:ProxyPort"
$script:Cooldown = if ($env:OC_COOLDOWN) { [int]$env:OC_COOLDOWN } else { 45 }
$script:NoRotate = if ($env:OC_NO_ROTATE) { $env:OC_NO_ROTATE } else { '0' }
$script:FatalPattern = 'Free usage limit reached|FreeUsageLimitError|provider\.free-limit|QuotaExceeded|Rate limit exceeded'
$script:StateDir = Join-Path $env:LOCALAPPDATA 'opencode-free'
$script:PidFile = Join-Path $script:StateDir 'wrapper.pid'
$script:LogOut = Join-Path $script:StateDir 'launch.log'
$script:AppExe = ''
$script:AppPattern = ''
$script:WarpCli = ''
$script:LogFile = ''
$script:UseProxy = $false
$script:AppProcess = $null
$script:ProxyIp = ''
$script:WarpError = ''
$script:LastRotation = 0L
$script:Rotations = 0
$script:StopRequested = $false

function Show-Usage {
    @'
opencode-free.ps1, OpenCode free-tier WARP rotation wrapper

Usage:
  powershell -NoProfile -ExecutionPolicy Bypass -File opencode-free.ps1
  powershell -NoProfile -ExecutionPolicy Bypass -File opencode-free.ps1 -Help

Environment:
  OC_APP          OpenCode application executable (auto-detected if unset)
  OC_WARP         warp-cli executable (auto-detected if unset)
  OC_LOG          OpenCode log file (auto-detected if unset)
  OC_PROXY_PORT   WARP proxy port (default: 40000)
  OC_COOLDOWN     Minimum seconds between rotations (default: 45)
  OC_NO_ROTATE    Set to 1 to disable automatic rotation (default: 0)
'@
}

if ($ShowHelp -or $Argument -in @('-h', '-help', '--help', '/?', 'help', 'Help')) {
    Show-Usage
    exit 0
}

function Write-Status {
    param(
        [Parameter(Mandatory = $true)][string]$Message,
        [ConsoleColor]$Color = [ConsoleColor]::DarkGray
    )
    Write-Host $Message -ForegroundColor $Color
    try {
        $stamp = Get-Date -Format 'HH:mm:ss'
        Add-Content -LiteralPath $script:LogOut -Value "[$stamp] $Message" -Encoding UTF8
    } catch { }
}

function Find-Application {
    if ($env:OC_APP) {
        if (Test-Path -LiteralPath $env:OC_APP -PathType Leaf) {
            return (Get-Item -LiteralPath $env:OC_APP).FullName
        }
        $command = Get-Command -Name $env:OC_APP -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
        if ($command) { return $command.Source }
    }

    $candidates = @()
    foreach ($base in @($env:ProgramFiles, ${env:ProgramFiles(x86)}, $env:LOCALAPPDATA, $env:APPDATA)) {
        if (-not $base) { continue }
        $candidates += @(
            (Join-Path $base 'OpenCode\OpenCode.exe'),
            (Join-Path $base 'opencode\opencode.exe'),
            (Join-Path $base 'Programs\OpenCode\OpenCode.exe'),
            (Join-Path $base 'Programs\opencode\opencode.exe'),
            (Join-Path $base 'OpenCode\opencode.exe')
        )
    }
    if ($env:USERPROFILE) {
        $candidates += @(
            (Join-Path $env:USERPROFILE 'AppData\Local\Programs\OpenCode\OpenCode.exe'),
            (Join-Path $env:USERPROFILE 'AppData\Local\Programs\opencode\opencode.exe'),
            (Join-Path $env:USERPROFILE 'scoop\apps\opencode\current\opencode.exe')
        )
    }
    foreach ($candidate in $candidates) {
        if (Test-Path -LiteralPath $candidate -PathType Leaf) { return $candidate }
    }
    foreach ($name in @('opencode.exe', 'OpenCode.exe', 'opencode', 'OpenCode')) {
        $command = Get-Command -Name $name -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
        if ($command) { return $command.Source }
    }
    return ''
}

function Find-Warp {
    if ($env:OC_WARP) {
        if (Test-Path -LiteralPath $env:OC_WARP -PathType Leaf) {
            return (Get-Item -LiteralPath $env:OC_WARP).FullName
        }
        $command = Get-Command -Name $env:OC_WARP -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
        if ($command) { return $command.Source }
    }
    $command = Get-Command -Name 'warp-cli.exe' -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    if (-not $command) { $command = Get-Command -Name 'warp-cli' -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1 }
    if ($command) { return $command.Source }

    foreach ($base in @($env:ProgramFiles, ${env:ProgramFiles(x86)})) {
        if (-not $base) { continue }
        $candidate = Join-Path $base 'Cloudflare\Cloudflare WARP\warp-cli.exe'
        if (Test-Path -LiteralPath $candidate -PathType Leaf) { return $candidate }
    }
    return ''
}

function Find-LogFile {
    if ($env:OC_LOG) { return $env:OC_LOG }
    $candidates = @()
    foreach ($base in @($env:APPDATA, $env:LOCALAPPDATA)) {
        if (-not $base) { continue }
        $candidates += @(
            (Join-Path $base 'opencode\log\opencode.log'),
            (Join-Path $base 'opencode\logs\opencode.log'),
            (Join-Path $base 'OpenCode\log\opencode.log'),
            (Join-Path $base 'OpenCode\logs\opencode.log')
        )
    }
    foreach ($candidate in $candidates) {
        if (Test-Path -LiteralPath $candidate -PathType Leaf) { return $candidate }
    }
    if ($candidates.Count -gt 0) { return $candidates[0] }
    return Join-Path $script:StateDir 'opencode.log'
}

function Get-TargetProcesses {
    $matches = @()
    $all = Get-CimInstance Win32_Process -ErrorAction SilentlyContinue
    foreach ($process in $all) {
        if ($script:AppProcess -and $process.ProcessId -eq $script:AppProcess.Id) {
            $matches += $process
            continue
        }
        $exeMatch = $false
        if ($script:AppExe -and $process.ExecutablePath) {
            $exeMatch = [string]::Equals($process.ExecutablePath, $script:AppExe, [StringComparison]::OrdinalIgnoreCase)
        }
        $serviceMatch = $process.CommandLine -match 'opencode-cli serve --service'
        if ($exeMatch -or $serviceMatch) { $matches += $process }
    }
    return $matches
}

function Test-AppRunning {
    if ($script:AppProcess) {
        try {
            $script:AppProcess.Refresh()
            if (-not $script:AppProcess.HasExited) { return $true }
        } catch { }
    }
    return (@(Get-TargetProcesses).Count -gt 0)
}

function Stop-App {
    param([switch]$Force)
    $targets = @(Get-TargetProcesses)
    foreach ($target in $targets) {
        try {
            Stop-Process -Id ([int]$target.ProcessId) -Force:$Force -ErrorAction SilentlyContinue
        } catch { }
    }
    if (-not $Force) {
        for ($i = 0; $i -lt 20; $i++) {
            if (-not (Test-AppRunning)) { return }
            Start-Sleep -Milliseconds 200
        }
        foreach ($target in @(Get-TargetProcesses)) {
            try { Stop-Process -Id ([int]$target.ProcessId) -Force -ErrorAction SilentlyContinue } catch { }
        }
        Start-Sleep -Milliseconds 300
    }
}

function Invoke-ProxyTrace {
    $curl = Get-Command -Name 'curl.exe' -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    if (-not $curl) { return $null }
    $result = @(& $curl.Source '-fsS' '--max-time' '8' '--proxy' $script:ProxyUrl 'https://www.cloudflare.com/cdn-cgi/trace' 2>$null)
    if ($LASTEXITCODE -ne 0) { return $null }
    return ($result -join "`n")
}

function Test-Proxy {
    $trace = Invoke-ProxyTrace
    return ($null -ne $trace -and $trace -match '(?m)^warp=on\s*$')
}

function Get-ProxyIp {
    $trace = Invoke-ProxyTrace
    if ($null -eq $trace) { return '' }
    $line = $trace -split "`r?`n" | Where-Object { $_ -match '^ip=' } | Select-Object -First 1
    if ($line) { return $line.Substring(3) }
    return ''
}

function Invoke-Warp {
    param([Parameter(ValueFromRemainingArguments = $true)][string[]]$WarpArguments)
    $stdout = Join-Path $script:StateDir 'warp.stdout.tmp'
    $stderr = Join-Path $script:StateDir 'warp.stderr.tmp'
    try {
        $proc = Start-Process -FilePath $script:WarpCli -ArgumentList $WarpArguments -PassThru -WindowStyle Hidden -RedirectStandardOutput $stdout -RedirectStandardError $stderr
        if (-not $proc.WaitForExit(40000)) {
            Stop-Process -Id $proc.Id -Force -ErrorAction SilentlyContinue
            $script:WarpError = 'warp-cli command timed out'
            return $false
        }
        $proc.Refresh()
        if ($proc.ExitCode -ne 0) {
            $text = ''
            if (Test-Path -LiteralPath $stderr) { $text += Get-Content -LiteralPath $stderr -Raw -ErrorAction SilentlyContinue }
            if (Test-Path -LiteralPath $stdout) { $text += Get-Content -LiteralPath $stdout -Raw -ErrorAction SilentlyContinue }
            $script:WarpError = (($text -replace '\s+', ' ').Trim())
            if ($script:WarpError.Length -gt 200) { $script:WarpError = $script:WarpError.Substring(0, 200) }
            return $false
        }
        return $true
    } catch {
        $script:WarpError = $_.Exception.Message
        return $false
    } finally {
        Remove-Item -LiteralPath $stdout, $stderr -Force -ErrorAction SilentlyContinue
    }
}

function Wait-ForProxy {
    for ($i = 0; $i -lt 25; $i++) {
        if (Test-Proxy) { return $true }
        Start-Sleep -Seconds 1
    }
    return $false
}

function Invoke-WarpRotation {
    $oldIp = Get-ProxyIp
    $script:ProxyIp = ''
    $script:WarpError = ''
    for ($tryNumber = 1; $tryNumber -le 3; $tryNumber++) {
        [void](Invoke-Warp mode proxy)
        [void](Invoke-Warp proxy port $script:ProxyPort)
        [void](Invoke-Warp disconnect)
        Start-Sleep -Seconds 1
        [void](Invoke-Warp --accept-tos registration delete)
        Start-Sleep -Seconds 1
        [void](Invoke-Warp --accept-tos registration new)
        Start-Sleep -Seconds 1
        [void](Invoke-Warp connect)
        if (-not (Wait-ForProxy)) { continue }
        $newIp = Get-ProxyIp
        if (-not $newIp) { continue }
        if ($oldIp -and $newIp -eq $oldIp -and $tryNumber -lt 3) { continue }
        $script:ProxyIp = $newIp
        return $true
    }
    return $false
}

function Start-OpenCode {
    $proxyNames = @('HTTP_PROXY', 'HTTPS_PROXY', 'ALL_PROXY', 'NO_PROXY', 'http_proxy', 'https_proxy', 'all_proxy', 'no_proxy')
    $saved = @{}
    foreach ($name in $proxyNames) { $saved[$name] = [Environment]::GetEnvironmentVariable($name, 'Process') }
    try {
        if ($script:UseProxy) {
            $env:HTTP_PROXY = $script:ProxyUrl; $env:HTTPS_PROXY = $script:ProxyUrl; $env:ALL_PROXY = $script:ProxyUrl; $env:NO_PROXY = 'localhost,127.0.0.1,::1'
            $env:http_proxy = $script:ProxyUrl; $env:https_proxy = $script:ProxyUrl; $env:all_proxy = $script:ProxyUrl; $env:no_proxy = 'localhost,127.0.0.1,::1'
        } else {
            foreach ($name in $proxyNames) { [Environment]::SetEnvironmentVariable($name, $null, 'Process') }
        }
        $script:AppProcess = Start-Process -FilePath $script:AppExe -PassThru
    } finally {
        foreach ($name in $proxyNames) { [Environment]::SetEnvironmentVariable($name, $saved[$name], 'Process') }
    }
}

function Get-LogOffset {
    if (Test-Path -LiteralPath $script:LogFile -PathType Leaf) {
        return ([long](Get-Item -LiteralPath $script:LogFile).Length)
    }
    return [long]0
}

function Get-LogChunk {
    param([long]$Offset)
    if (-not (Test-Path -LiteralPath $script:LogFile -PathType Leaf)) { return '' }
    $stream = $null
    try {
        $stream = [System.IO.File]::Open($script:LogFile, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, [System.IO.FileShare]::ReadWrite)
        if ($Offset -gt $stream.Length) { $Offset = 0 }
        [void]$stream.Seek($Offset, [System.IO.SeekOrigin]::Begin)
        $reader = New-Object System.IO.StreamReader($stream, [System.Text.Encoding]::UTF8, $true)
        $chunk = $reader.ReadToEnd()
        $reader.Dispose()
        $stream = $null
        return $chunk
    } catch { return '' }
    finally { if ($stream) { $stream.Dispose() } }
}

function Start-Wrapper {
    New-Item -ItemType Directory -Path $script:StateDir -Force | Out-Null
    Set-Content -LiteralPath $script:LogOut -Value '' -Encoding UTF8
    Write-Status "opencode-free $script:Version" Green
    Write-Status '  keeps the free tier alive by moving the egress IP' DarkGray
    Write-Status "  state dir: $script:StateDir" DarkGray

    if (Test-Path -LiteralPath $script:PidFile) {
        $oldPidText = (Get-Content -LiteralPath $script:PidFile -Raw -ErrorAction SilentlyContinue).Trim()
        $oldPid = 0
        if ([int]::TryParse($oldPidText, [ref]$oldPid) -and $oldPid -ne $PID) {
            $oldProcess = Get-CimInstance Win32_Process -Filter "ProcessId = $oldPid" -ErrorAction SilentlyContinue
            if ($oldProcess -and $oldProcess.CommandLine -match 'opencode-free\.ps1') {
                Stop-Process -Id $oldPid -ErrorAction SilentlyContinue
                for ($i = 0; $i -lt 25 -and (Get-Process -Id $oldPid -ErrorAction SilentlyContinue); $i++) { Start-Sleep -Milliseconds 200 }
                if (Get-Process -Id $oldPid -ErrorAction SilentlyContinue) { Stop-Process -Id $oldPid -Force -ErrorAction SilentlyContinue }
            }
        }
    }
    Set-Content -LiteralPath $script:PidFile -Value $PID -Encoding ASCII

    $script:AppExe = Find-Application
    $script:WarpCli = Find-Warp
    $script:LogFile = Find-LogFile
    if (-not $script:AppExe) {
        Write-Status '  [err] OpenCode not found.' Red
        Write-Status '        Set OC_APP to the full path of the OpenCode executable.' DarkGray
        exit 1
    }
    $script:AppPattern = [regex]::Escape($script:AppExe)
    Write-Status "  app : $script:AppExe" DarkGray
    Write-Status "  log : $script:LogFile" DarkGray

    Stop-App
    if (-not $script:WarpCli) {
        Write-Status '  [warp] not installed, running direct, no rotation' Yellow
    } elseif ($script:NoRotate -eq '1') {
        Write-Status '  [warp] rotation disabled by OC_NO_ROTATE' Yellow
    } else {
        Write-Status '  [warp] rotating egress...' Cyan
        if (Invoke-WarpRotation) {
            $script:UseProxy = $true
            Write-Status "  [warp] exit $script:ProxyIp" Cyan
        } else {
            $suffix = if ($script:WarpError) { " ($script:WarpError)" } else { '' }
            Write-Status "  [warp] rotation failed, running direct$suffix" Yellow
        }
    }
    $script:LastRotation = [DateTimeOffset]::Now.ToUnixTimeSeconds()

    while (-not $script:StopRequested) {
        $offset = Get-LogOffset
        Start-OpenCode
        Start-Sleep -Seconds 1
        if (-not (Test-AppRunning)) {
            Write-Status '  [err] failed to launch app' Red
            exit 1
        }
        Write-Status "  [ok] opencode started, pid $($script:AppProcess.Id)" Green

        while (-not $script:StopRequested) {
            Start-Sleep -Seconds 2
            if (-not (Test-AppRunning)) {
                Write-Status '  [exit] app closed' DarkGray
                return
            }
            $size = Get-LogOffset
            if ($size -lt $offset) { $offset = 0 }
            if ($size -eq $offset) { continue }
            $chunk = Get-LogChunk -Offset $offset
            $offset = $size
            if (-not $chunk -or $chunk -notmatch $script:FatalPattern) { continue }

            if ($script:NoRotate -eq '1') {
                Write-Status '  [limit] free quota hit (rotation disabled by OC_NO_ROTATE)' Yellow
                continue
            }
            if (-not $script:WarpCli) {
                Write-Status '  [limit] free quota hit (warp-cli not installed, cannot rotate)' Yellow
                continue
            }
            $now = [DateTimeOffset]::Now.ToUnixTimeSeconds()
            if (($now - $script:LastRotation) -lt $script:Cooldown) {
                $wait = [int]($script:Cooldown - ($now - $script:LastRotation))
                Write-Status "  [limit] free quota hit again, waiting ${wait}s for cooldown" Yellow
                Start-Sleep -Seconds $wait
                if (-not (Test-AppRunning)) {
                    Write-Status '  [exit] app closed' DarkGray
                    return
                }
            }

            Write-Status '  [limit] free quota hit' Yellow
            Stop-App
            $done = $false
            for ($tryNumber = 1; $tryNumber -le 2; $tryNumber++) {
                Write-Status "  [warp] rotating (try $tryNumber)" Cyan
                if (Invoke-WarpRotation) { $done = $true; break }
                Start-Sleep -Seconds 2
            }
            $script:LastRotation = [DateTimeOffset]::Now.ToUnixTimeSeconds()
            if ($done) {
                $script:UseProxy = $true
                $script:Rotations++
                Write-Status "  [warp] exit $script:ProxyIp" Cyan
                Write-Status "  [rot] count $script:Rotations" Cyan
            } else {
                $script:UseProxy = $false
                $suffix = if ($script:WarpError) { " ($script:WarpError)" } else { '' }
                Write-Status "  [warp] rotation failed, starting direct$suffix" Red
            }
            Start-Sleep -Seconds 1
            break
        }
    }
}

$script:CancelHandler = [ConsoleCancelEventHandler]{
    param($sender, $eventArgs)
    $eventArgs.Cancel = $true
    $script:StopRequested = $true
    Write-Status '  [stop] stopping opencode-free' DarkGray
    Stop-App
}
[Console]::add_CancelKeyPress($script:CancelHandler)
try {
    Start-Wrapper
} finally {
    [Console]::remove_CancelKeyPress($script:CancelHandler)
    if ($script:AppExe) { Stop-App }
    if (Test-Path -LiteralPath $script:PidFile) {
        $currentPid = (Get-Content -LiteralPath $script:PidFile -Raw -ErrorAction SilentlyContinue).Trim()
        if ($currentPid -eq [string]$PID) { Remove-Item -LiteralPath $script:PidFile -Force -ErrorAction SilentlyContinue }
    }
}
