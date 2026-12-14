<#
.SYNOPSIS
  Admin part of the proxy job (ci/proxy-test.ps1 is the user part): certificates, an intercepting HTTP proxy and a TLS registry
  on the runner's primary IP, the interception CA in the machine's root store, and the firewall rules. Writes $Root\ip.txt.
.DESCRIPTION
  The engine must reach the world only through the proxy: direct TCP 80 and 443 of its runsc.exe are blocked (not 3128 of
  the proxy, not 5443 of the registry). The test user's LOCALAPPDATA is C:\px\home, so that the engine's path is predictable.
.PARAMETER Root     work folder (C:\px): bin\ (proxytest.exe, podman-portable.exe), certs\, work\, home\
.PARAMETER Tool     built proxytest.exe, copied to $Root\bin
#>
param([Parameter(Mandatory)][string]$Tool, [string]$Root = 'C:\px')
$ErrorActionPreference = 'Stop'
$bin = "$Root\bin"; $certs = "$Root\certs"; $work = "$Root\work"; $home_ = "$Root\home"
New-Item -ItemType Directory -Force $bin, $certs, $work, $home_ | Out-Null
$tool = Join-Path $bin 'proxytest.exe'
if ((Resolve-Path $Tool).Path -ne $tool) { Copy-Item $Tool $tool -Force }

# The runner's primary IPv4: the default route's interface. Not loopback, which the engine cannot reach.
$route = Get-NetRoute -DestinationPrefix 0.0.0.0/0 | Sort-Object { $_.RouteMetric + (Get-NetIPInterface -InterfaceIndex $_.ifIndex -AddressFamily IPv4).InterfaceMetric } | Select-Object -First 1
$ip = (Get-NetIPAddress -InterfaceIndex $route.ifIndex -AddressFamily IPv4 | Where-Object { $_.IPAddress -notmatch '^169\.254\.' } | Select-Object -First 1).IPAddress
if (-not $ip) { throw 'no primary IPv4 address' }
"proxy-setup: host IP $ip"
Set-Content "$Root\ip.txt" $ip -NoNewline

& $tool certs $certs $ip
if ($LASTEXITCODE) { throw 'certs failed' }
# Seed image for the engine, which cannot pull before the checks have made pulling work (direct egress is still open here).
& $tool save docker.io/library/busybox:1.36 "$work\busybox.tar"
if ($LASTEXITCODE) { throw 'save failed' }

# Host trust: the interception CA in the machine's root store (the engine imports the host's trusted roots).
Import-Certificate -FilePath "$certs\proxy-ca.crt" -CertStoreLocation Cert:\LocalMachine\Root | Out-Null

# Inbound: the proxy and the registry are reached from the engine on this very host.
New-NetFirewallRule -DisplayName 'proxytest in' -Direction Inbound -Action Allow -Program $tool -Protocol TCP | Out-Null

# Outbound: no direct web access for the engine. The version folder is the launcher's versionDir (payload.go).
$version = (& "$bin\podman-portable.exe" version | Out-String).Trim()
$runsc = "$home_\podman-portable\$($version -replace '[^A-Za-z0-9._-]', '_')\runsc.exe"
"proxy-setup: blocking TCP 80 and 443 for $runsc"
New-NetFirewallRule -DisplayName 'proxytest no direct web' -Direction Outbound -Action Block -Program $runsc -Protocol TCP -RemotePort 80, 443 | Out-Null

$log = "$work\proxy.log"
New-Item -ItemType File -Force $log | Out-Null
Start-Process $tool -ArgumentList 'proxy', '-listen', "${ip}:3128", '-ca', $certs, '-log', $log -WindowStyle Hidden -RedirectStandardError "$work\proxy.err"
Start-Process $tool -ArgumentList 'registry', '-listen', "${ip}:5443", '-cert', "$certs\registry.crt", '-key', "$certs\registry.key" -WindowStyle Hidden -RedirectStandardError "$work\registry.err"
foreach ($port in 3128, 5443) {
  $up = $false
  foreach ($i in 1..30) {
    $c = [Net.Sockets.TcpClient]::new()
    try { $c.Connect($ip, $port); $up = $true } catch { Start-Sleep -Seconds 1 } finally { $c.Dispose() }
    if ($up) { break }
  }
  if (-not $up) { Get-Content "$work\*.err" -ErrorAction SilentlyContinue; throw "nothing listens on ${ip}:$port" }
  "proxy-setup: ${ip}:$port answers"
}
