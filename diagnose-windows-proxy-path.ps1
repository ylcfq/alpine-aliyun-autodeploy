[CmdletBinding()]
param(
    [string]$Target = '47.245.28.12',
    [int]$SshPort = 22,
    [int]$TlsPort = 443,
    [string]$Label = 'current',
    [string]$OutputPath = ''
)

$Report = [System.Collections.Generic.List[string]]::new()

function Add-ReportLine {
    param([string]$Text = '')
    $Report.Add($Text)
    Write-Host $Text
}

function Add-Section {
    param([string]$Title)
    Add-ReportLine ''
    Add-ReportLine "--- $Title ---"
}

function Add-CommandOutput {
    param([object]$Value)
    if ($null -eq $Value) {
        return
    }
    foreach ($line in (($Value | Out-String -Width 220).TrimEnd() -split "`r?`n")) {
        Add-ReportLine $line
    }
}

function Protect-ProxyValue {
    param([object]$Value)
    if ($null -eq $Value) {
        return ''
    }
    $text = [string]$Value
    return [regex]::Replace($text, '(?i)(https?|socks5?)://[^/\s:@]+:[^/\s@]+@', '$1://***:***@')
}

function Test-RawTcp {
    param(
        [string]$HostName,
        [int]$Port,
        [bool]$ExpectSshBanner = $false
    )

    $client = New-Object System.Net.Sockets.TcpClient
    $stopwatch = [System.Diagnostics.Stopwatch]::StartNew()
    try {
        $async = $client.BeginConnect($HostName, $Port, $null, $null)
        if (-not $async.AsyncWaitHandle.WaitOne(5000)) {
            $stopwatch.Stop()
            Add-ReportLine ("TCP {0}: TIMEOUT during connect ({1} ms)" -f $Port, $stopwatch.ElapsedMilliseconds)
            return
        }
        $client.EndConnect($async)
        $stopwatch.Stop()
        $stream = $client.GetStream()
        $stream.ReadTimeout = 5000
        $buffer = New-Object byte[] 256
        try {
            $read = $stream.Read($buffer, 0, $buffer.Length)
            $text = [System.Text.Encoding]::ASCII.GetString($buffer, 0, $read).Trim()
            if ($ExpectSshBanner -and $text.StartsWith('SSH-')) {
                Add-ReportLine ("TCP {0}: OPEN, SSH banner received in {1} ms: {2}" -f $Port, $stopwatch.ElapsedMilliseconds, $text)
            } elseif ($ExpectSshBanner) {
                Add-ReportLine ("TCP {0}: OPEN, but unexpected SSH banner/data in {1} ms: {2}" -f $Port, $stopwatch.ElapsedMilliseconds, $text)
            } else {
                Add-ReportLine ("TCP {0}: OPEN, application data received in {1} ms: {2}" -f $Port, $stopwatch.ElapsedMilliseconds, $text)
            }
        } catch [System.IO.IOException] {
            if ($ExpectSshBanner) {
                Add-ReportLine ("TCP {0}: OPEN, but no SSH banner within 5 seconds" -f $Port)
            } else {
                Add-ReportLine ("TCP {0}: OPEN, no application banner (normal for REALITY/TLS listeners)" -f $Port)
            }
        }
    } catch {
        Add-ReportLine ("TCP {0}: ERROR {1}" -f $Port, $_.Exception.Message)
    } finally {
        if ($null -ne $client) {
            $client.Close()
        }
    }
}

Add-ReportLine 'Windows proxy/SSH path diagnostic (read-only)'
Add-ReportLine ("Label: {0}  Target: {1}  Time: {2}" -f $Label, $Target, (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'))

Add-Section 'Proxy settings'
$internetSettings = Get-ItemProperty -Path 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Internet Settings' -ErrorAction SilentlyContinue
if ($null -ne $internetSettings) {
    Add-ReportLine ("WinINET ProxyEnable: {0}" -f $internetSettings.ProxyEnable)
    Add-ReportLine ("WinINET ProxyServer: {0}" -f (Protect-ProxyValue $internetSettings.ProxyServer))
    Add-ReportLine ("WinINET AutoConfigURL: {0}" -f (Protect-ProxyValue $internetSettings.AutoConfigURL))
}
Add-ReportLine 'WinHTTP proxy:'
Add-CommandOutput (netsh winhttp show proxy 2>&1)
foreach ($name in 'HTTP_PROXY', 'HTTPS_PROXY', 'ALL_PROXY', 'NO_PROXY') {
    Add-ReportLine ("Environment {0}: {1}" -f $name, (Protect-ProxyValue ([Environment]::GetEnvironmentVariable($name))))
}

Add-Section 'Proxy/VPN processes'
$processPattern = 'clash|mihomo|v2ray|sing-box|singbox|nekoray|hiddify|shadowsocks|outline|tun2socks|wireguard|warp'
$processes = Get-Process -ErrorAction SilentlyContinue | Where-Object { $_.ProcessName -match $processPattern }
if ($processes) {
    foreach ($process in $processes) {
        $path = ''
        try { $path = $process.Path } catch { }
        Add-ReportLine ("PID={0} Name={1} Path={2}" -f $process.Id, $process.ProcessName, $path)
    }
} else {
    Add-ReportLine 'No common proxy/VPN process was detected.'
}

Add-Section 'Common local proxy listeners'
$commonPorts = 1080, 10808, 10809, 7890, 7891, 7892, 7897, 9090, 20170, 20171
$listenerFound = $false
foreach ($port in $commonPorts) {
    $listeners = Get-NetTCPConnection -State Listen -LocalPort $port -ErrorAction SilentlyContinue
    foreach ($listener in $listeners) {
        $listenerFound = $true
        $owner = Get-Process -Id $listener.OwningProcess -ErrorAction SilentlyContinue
        Add-ReportLine ("Listening {0}:{1} PID={2} Process={3}" -f $listener.LocalAddress, $port, $listener.OwningProcess, $owner.ProcessName)
    }
}
if (-not $listenerFound) {
    Add-ReportLine 'No common local proxy listener was detected; a TUN/WFP mode may not use a local port.'
}

Add-Section 'Network adapters and routes'
Add-CommandOutput (Get-NetAdapter -ErrorAction SilentlyContinue |
    Where-Object Status -eq 'Up' |
    Select-Object Name, InterfaceDescription, Status, LinkSpeed)
Add-CommandOutput (Get-NetRoute -AddressFamily IPv4 -DestinationPrefix '0.0.0.0/0' -ErrorAction SilentlyContinue |
    Sort-Object RouteMetric |
    Select-Object DestinationPrefix, NextHop, InterfaceAlias, RouteMetric, InterfaceMetric)

Add-Section 'Raw TCP tests (not HTTP proxy-aware)'
Test-RawTcp -HostName $Target -Port $SshPort -ExpectSshBanner $true
Test-RawTcp -HostName $Target -Port $TlsPort -ExpectSshBanner $false

Add-Section 'Firewall profile'
Add-CommandOutput (Get-NetFirewallProfile -ErrorAction SilentlyContinue |
    Select-Object Name, Enabled, DefaultInboundAction, DefaultOutboundAction)

Add-Section 'Interpretation'
Add-ReportLine 'Run this script once with the proxy disabled and once with it enabled, using different -Label and -OutputPath values.'
Add-ReportLine 'A difference in raw TCP/SSH results while only the proxy state changes points to TUN/WFP interception or a proxy route rule.'
Add-ReportLine 'WinINET/WinHTTP proxy values alone do not normally affect OpenSSH; a system-level TUN/WFP mode can affect both OpenSSH and the Alibaba VNC page.'

if (-not [string]::IsNullOrWhiteSpace($OutputPath)) {
    Add-ReportLine "Saved report: $OutputPath"
    $Report | Set-Content -LiteralPath $OutputPath -Encoding UTF8
}
