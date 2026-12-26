# Pester tests for cfw Tor helpers and config validation.
# Run from the repository root (Pester 3.4+; Windows PowerShell 5.1 ships with Pester 3.4):
#   Invoke-Pester ./Tests/cfw.tests.ps1
# If Pester is not installed:
#   Install-Module Pester -Scope CurrentUser
# Without Pester the file is still valid PowerShell and can be syntax-checked with:
#   [System.Management.Automation.Language.Parser]::ParseFile((Resolve-Path ./Tests/cfw.tests.ps1), [ref]$t, [ref]$e)

$script:CfwRoot = Split-Path -Parent $PSScriptRoot
$script:CfwScript = Join-Path $script:CfwRoot 'cfw.ps1'
$script:TestDataDir = Join-Path ([System.IO.Path]::GetTempPath()) 'cfw-pester-tests'
if (Test-Path -LiteralPath $script:TestDataDir) { Remove-Item -LiteralPath $script:TestDataDir -Recurse -Force -ErrorAction SilentlyContinue }
$null = New-Item -ItemType Directory -Path $script:TestDataDir -Force

$savedDataDir = $env:CFW_DATA_DIR
$savedLibraryFlag = $env:CFW_LIBRARY_ONLY
$env:CFW_DATA_DIR = $script:TestDataDir
$env:CFW_LIBRARY_ONLY = '1'
try {
    . $script:CfwScript
} finally {
    if ($null -eq $savedLibraryFlag) { Remove-Item Env:CFW_LIBRARY_ONLY -ErrorAction SilentlyContinue } else { $env:CFW_LIBRARY_ONLY = $savedLibraryFlag }
    if ($null -eq $savedDataDir) { Remove-Item Env:CFW_DATA_DIR -ErrorAction SilentlyContinue } else { $env:CFW_DATA_DIR = $savedDataDir }
}

function script:Start-TorControlServer {
    param(
        [string]$ExpectedAuthLine = '',
        [switch]$RejectAll
    )
    $probe = New-Object System.Net.Sockets.TcpListener([System.Net.IPAddress]::Loopback, 0)
    $probe.Start()
    $port = ([System.Net.IPEndPoint]$probe.LocalEndpoint).Port
    $probe.Stop()
    $state = [hashtable]::Synchronized(@{
        Ready = $false
        Stop = $false
        Connections = 0
        Lines = New-Object System.Collections.ArrayList
    })
    $server = {
        param($Port, $ExpectedAuthLine, $RejectAll, $State)
        $listener = $null
        try {
            $listener = New-Object System.Net.Sockets.TcpListener([System.Net.IPAddress]::Loopback, $Port)
            $listener.Start()
            $State.Ready = $true
            while (-not $State.Stop) {
                if (-not $listener.Pending()) { Start-Sleep -Milliseconds 15; continue }
                $client = $listener.AcceptTcpClient()
                $State.Connections = [int]$State.Connections + 1
                try {
                    $client.ReceiveTimeout = 3000
                    $client.SendTimeout = 3000
                    $stream = $client.GetStream()
                    $reader = New-Object System.IO.StreamReader($stream, [System.Text.Encoding]::ASCII)
                    $writer = New-Object System.IO.StreamWriter($stream, (New-Object System.Text.UTF8Encoding($false)))
                    $writer.AutoFlush = $true
                    $writer.NewLine = "`r`n"
                    while ($true) {
                        $line = $reader.ReadLine()
                        if ($null -eq $line) { break }
                        $null = $State.Lines.Add($line)
                        if ($line -like 'AUTHENTICATE*') {
                            if ((-not $RejectAll) -and ($line -eq $ExpectedAuthLine)) {
                                $writer.WriteLine('250 OK')
                            } else {
                                $writer.WriteLine('515 Authentication failed')
                                break
                            }
                        } elseif ($line -eq 'SIGNAL NEWNYM') {
                            $writer.WriteLine('250 OK')
                        } elseif ($line -eq 'QUIT') {
                            break
                        } else {
                            $writer.WriteLine('510 Unrecognized command')
                        }
                    }
                } catch { } finally { try { $client.Close() } catch { } }
            }
        } catch { } finally { if ($listener) { try { $listener.Stop() } catch { } } }
    }
    $ps = [powershell]::Create()
    $null = $ps.AddScript($server).AddArgument($port).AddArgument($ExpectedAuthLine).AddArgument([bool]$RejectAll).AddArgument($state)
    $async = $ps.BeginInvoke()
    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    while (-not $state.Ready -and $sw.Elapsed.TotalSeconds -lt 5) { Start-Sleep -Milliseconds 20 }
    if (-not $state.Ready) {
        try { $ps.Dispose() } catch { }
        throw 'mock Tor control server did not start'
    }
    return @{ Port = $port; State = $state; PowerShell = $ps; Async = $async }
}

function script:Stop-TorControlServer {
    param($Server)
    if ($null -eq $Server) { return }
    try { $Server.State.Stop = $true } catch { }
    try { $null = $Server.PowerShell.EndInvoke($Server.Async) } catch { }
    try { $Server.PowerShell.Dispose() } catch { }
}

Describe 'Get-TorPrefs' {
    It 'returns safe defaults for null prefs' {
        $tor = Get-TorPrefs -Prefs $null
        $tor.enabled | Should Be $false
        $tor.managed | Should Be $false
        $tor.socksPort | Should Be 0
        $tor.port | Should Be 0
        $tor.controlPort | Should Be 0
        $tor.pid | Should Be 0
    }

    It 'reads tor fields from a hashtable prefs object' {
        $prefs = @{ tor = [ordered]@{ enabled = $true; socksPort = 9060; port = 9060; controlPort = 9061; managed = $true; pid = 4321 } }
        $tor = Get-TorPrefs -Prefs $prefs
        $tor.enabled | Should Be $true
        $tor.managed | Should Be $true
        $tor.socksPort | Should Be 9060
        $tor.port | Should Be 9060
        $tor.controlPort | Should Be 9061
        $tor.pid | Should Be 4321
    }

    It 'keeps socksPort authoritative over legacy port when both exist' {
        $prefs = @{ tor = [ordered]@{ socksPort = 9060; port = 9070; controlPort = 9061 } }
        $tor = Get-TorPrefs -Prefs $prefs
        $tor.socksPort | Should Be 9060
        $tor.port | Should Be 9070
        $tor.controlPort | Should Be 9061
    }

    It 'fills a missing socksPort from the legacy port field' {
        $prefs = @{ tor = [ordered]@{ port = 9080; controlPort = 9081 } }
        $tor = Get-TorPrefs -Prefs $prefs
        $tor.socksPort | Should Be 9080
        $tor.port | Should Be 9080
        $tor.controlPort | Should Be 9081
    }

    It 'reads JSON-shaped prefs and ignores invalid numbers' {
        $prefs = '{"tor":{"enabled":true,"port":9080,"controlPort":9081,"managed":true,"pid":99}}' | ConvertFrom-Json
        $tor = Get-TorPrefs -Prefs $prefs
        $tor.enabled | Should Be $true
        $tor.managed | Should Be $true
        $tor.socksPort | Should Be 9080
        $tor.port | Should Be 9080
        $tor.controlPort | Should Be 9081
        $tor.pid | Should Be 99

        $bad = @{ tor = @{ enabled = $false; pid = 'abc'; socksPort = 'x'; controlPort = 70000 } }
        $badTor = Get-TorPrefs -Prefs $bad
        $badTor.socksPort | Should Be 0
        $badTor.controlPort | Should Be 0
        $badTor.pid | Should Be 0
    }
}

Describe 'Get-TorPorts' {
    It 'uses saved prefs when config keys are not explicit' {
        $script:Config = [ordered]@{ port = 40000; torSocksPort = 9050; torControlPort = 9051 }
        $script:ConfigExplicit = @{}
        $prefs = @{ port = 40000; tor = [ordered]@{ socksPort = 9060; controlPort = 9061 } }
        $ports = Get-TorPorts -Prefs $prefs
        $ports.SocksPort | Should Be 9060
        $ports.ControlPort | Should Be 9061
    }

    It 'lets explicit config override saved prefs' {
        $script:Config = [ordered]@{ port = 40000; torSocksPort = 9070; torControlPort = 9071 }
        $script:ConfigExplicit = @{ torSocksPort = $true; torControlPort = $true }
        $prefs = @{ port = 40000; tor = [ordered]@{ socksPort = 9060; controlPort = 9061 } }
        $ports = Get-TorPorts -Prefs $prefs
        $ports.SocksPort | Should Be 9070
        $ports.ControlPort | Should Be 9071
    }

    It 'rejects equal Tor SOCKS and control ports' {
        $script:Config = [ordered]@{ port = 40000; torSocksPort = 9090; torControlPort = 9090 }
        $script:ConfigExplicit = @{ torSocksPort = $true; torControlPort = $true }
        { Get-TorPorts -Prefs @{ port = 40000 } } | Should Throw
    }

    It 'rejects a Tor SOCKS port that collides with the WARP proxy port' {
        $script:Config = [ordered]@{ port = 40000; torSocksPort = 40000; torControlPort = 9051 }
        $script:ConfigExplicit = @{ torSocksPort = $true; torControlPort = $true }
        { Get-TorPorts -Prefs @{ port = 40000 } } | Should Throw
    }

    It 'rejects a Tor control port that collides with the WARP proxy port' {
        $script:Config = [ordered]@{ port = 40000; torSocksPort = 9050; torControlPort = 40000 }
        $script:ConfigExplicit = @{ torSocksPort = $true; torControlPort = $true }
        { Get-TorPorts -Prefs @{ port = 40000 } } | Should Throw
    }

    It 'rejects a collision between explicit config and saved prefs' {
        $script:Config = [ordered]@{ port = 40000; torSocksPort = 9061; torControlPort = 9051 }
        $script:ConfigExplicit = @{ torSocksPort = $true }
        $prefs = @{ port = 40000; tor = [ordered]@{ socksPort = 9061; controlPort = 9061 } }
        { Get-TorPorts -Prefs $prefs } | Should Throw
    }
}

Describe 'Get-TorState' {
    It 'does not count a control-only listener as running' {
        $controlListener = New-Object System.Net.Sockets.TcpListener([System.Net.IPAddress]::Loopback, 0)
        $controlListener.Start()
        $controlPort = ([System.Net.IPEndPoint]$controlListener.LocalEndpoint).Port
        $probe = New-Object System.Net.Sockets.TcpListener([System.Net.IPAddress]::Loopback, 0)
        $probe.Start()
        $socksPort = ([System.Net.IPEndPoint]$probe.LocalEndpoint).Port
        $probe.Stop()
        try {
            $state = Get-TorState -SocksPort $socksPort -ControlPort $controlPort
            $state.SocksListening | Should Be $false
            $state.ControlListening | Should Be $true
            $state.Running | Should Be $false
        } finally {
            $controlListener.Stop()
        }
    }
}

Describe 'Send-TorNewNym' {
    It 'fails with an authentication error when the control port rejects auth' {
        $cookieFile = Join-Path $script:TestDataDir 'cookie-reject'
        [System.IO.File]::WriteAllBytes($cookieFile, [byte[]](0x01, 0x02, 0xAB))
        $env:CFW_TOR_COOKIE_FILE = $cookieFile
        $server = $null
        try {
            $server = Start-TorControlServer -RejectAll
            $result = Send-TorNewNym -ControlPort $server.Port -TimeoutMs 1500
            $result.Ok | Should Be $false
            ($result.Error -match 'authentication failed') | Should Be $true
        } finally {
            Stop-TorControlServer -Server $server
            Remove-Item Env:CFW_TOR_COOKIE_FILE -ErrorAction SilentlyContinue
            Remove-Item -LiteralPath $cookieFile -Force -ErrorAction SilentlyContinue
        }
    }

    It 'authenticates with the cookie and sends SIGNAL NEWNYM' {
        $cookieFile = Join-Path $script:TestDataDir 'cookie-ok'
        [System.IO.File]::WriteAllBytes($cookieFile, [byte[]](0xDE, 0xAD, 0xBE, 0xEF))
        $env:CFW_TOR_COOKIE_FILE = $cookieFile
        $server = $null
        try {
            $server = Start-TorControlServer -ExpectedAuthLine 'AUTHENTICATE deadbeef'
            $result = Send-TorNewNym -ControlPort $server.Port -TimeoutMs 1500
            $result.Ok | Should Be $true
            $result.Error | Should Be ''
            $lines = @($server.State.Lines)
            ($lines -contains 'AUTHENTICATE deadbeef') | Should Be $true
            ($lines -contains 'SIGNAL NEWNYM') | Should Be $true
        } finally {
            Stop-TorControlServer -Server $server
            Remove-Item Env:CFW_TOR_COOKIE_FILE -ErrorAction SilentlyContinue
            Remove-Item -LiteralPath $cookieFile -Force -ErrorAction SilentlyContinue
        }
    }

    It 'tries the next cookie candidate when the first existing cookie fails auth' {
        $staleFile = Join-Path $script:TestDataDir 'cookie-stale'
        [System.IO.File]::WriteAllBytes($staleFile, [byte[]](0x01, 0x01))
        $goodDir = $script:TorDataDir
        if (-not (Test-Path -LiteralPath $goodDir)) { $null = New-Item -ItemType Directory -Path $goodDir -Force }
        $goodFile = Join-Path $goodDir 'control_auth_cookie'
        [System.IO.File]::WriteAllBytes($goodFile, [byte[]](0xCA, 0xFE))
        $env:CFW_TOR_COOKIE_FILE = $staleFile
        $server = $null
        try {
            $server = Start-TorControlServer -ExpectedAuthLine 'AUTHENTICATE cafe'
            $result = Send-TorNewNym -ControlPort $server.Port -TimeoutMs 1500
            $result.Ok | Should Be $true
            $lines = @($server.State.Lines)
            ($lines -contains 'AUTHENTICATE 0101') | Should Be $true
            ($lines -contains 'AUTHENTICATE cafe') | Should Be $true
        } finally {
            Stop-TorControlServer -Server $server
            Remove-Item Env:CFW_TOR_COOKIE_FILE -ErrorAction SilentlyContinue
            Remove-Item -LiteralPath $staleFile -Force -ErrorAction SilentlyContinue
            Remove-Item -LiteralPath $goodFile -Force -ErrorAction SilentlyContinue
        }
    }
}

Describe 'Invoke-CfwConfig collision rejection' {
    It 'rejects a Tor SOCKS port that collides with the WARP proxy port' {
        $script:Config = [ordered]@{ port = 40000; probeUrl = 'https://cloudflare.com/cdn-cgi/trace'; maxAttempts = 3; timeoutSeconds = 8; torSocksPort = 9050; torControlPort = 9051 }
        $script:ConfigExplicit = @{}
        Remove-Item -LiteralPath $script:ConfigFile -Force -ErrorAction SilentlyContinue
        Remove-Item -LiteralPath $script:PrefsFile -Force -ErrorAction SilentlyContinue
        $code = Invoke-CfwConfig -Arguments @('set', 'torSocksPort', '40000')
        $code | Should Be 1
        (Test-Path -LiteralPath $script:ConfigFile) | Should Be $false
    }

    It 'rejects a WARP proxy port that collides with the Tor control port' {
        $script:Config = [ordered]@{ port = 40000; probeUrl = 'https://cloudflare.com/cdn-cgi/trace'; maxAttempts = 3; timeoutSeconds = 8; torSocksPort = 9050; torControlPort = 9051 }
        $script:ConfigExplicit = @{}
        Remove-Item -LiteralPath $script:ConfigFile -Force -ErrorAction SilentlyContinue
        Remove-Item -LiteralPath $script:PrefsFile -Force -ErrorAction SilentlyContinue
        $code = Invoke-CfwConfig -Arguments @('set', 'port', '9051')
        $code | Should Be 1
        (Test-Path -LiteralPath $script:ConfigFile) | Should Be $false
    }

    It 'rejects a config value that collides with saved Tor prefs' {
        $script:Config = [ordered]@{ port = 40000; probeUrl = 'https://cloudflare.com/cdn-cgi/trace'; maxAttempts = 3; timeoutSeconds = 8; torSocksPort = 9050; torControlPort = 9051 }
        $script:ConfigExplicit = @{}
        Remove-Item -LiteralPath $script:ConfigFile -Force -ErrorAction SilentlyContinue
        $prefsJson = '{"enabled":true,"port":40000,"tor":{"enabled":true,"socksPort":9050,"controlPort":9500,"managed":false,"pid":0}}'
        [System.IO.File]::WriteAllText($script:PrefsFile, $prefsJson, (New-Object System.Text.UTF8Encoding($false)))
        try {
            $code = Invoke-CfwConfig -Arguments @('set', 'torSocksPort', '9500')
            $code | Should Be 1
            (Test-Path -LiteralPath $script:ConfigFile) | Should Be $false
        } finally {
            Remove-Item -LiteralPath $script:PrefsFile -Force -ErrorAction SilentlyContinue
        }
    }
}
