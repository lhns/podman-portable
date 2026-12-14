<#
.SYNOPSIS
  User part of the proxy job, run as the standard CI user after ci/proxy-setup.ps1: the engine sits behind an intercepting
  HTTP proxy with direct web access blocked, next to a local TLS registry with its own CA. One "PROXY <name> PASS|FAIL" line
  per check (INFO for report-only ones) in $Work\results\proxy.txt; ci/proxy-table.py gates on it.
.DESCRIPTION
  Controls pass on any build and prove the setup. Feature rows need the engine to get the launcher's proxy variables and
  the config folder (<data>\config\containers, config\ca): they fail on a build without it. Guards pass either way.
.PARAMETER Exe   podman-portable.exe
.PARAMETER Ip    the host's IP (proxy 3128, registry 5443)
.PARAMETER Mode  stub mode (native, rewrite, rewrite-fxsave)
#>
param([Parameter(Mandatory)][string]$Exe, [Parameter(Mandatory)][string]$Ip, [string]$Mode = 'native', [string]$Root = 'C:\px')
$ErrorActionPreference = 'Continue'
# A predictable data folder, so that the setup can block this engine's runsc.exe by path.
$env:LOCALAPPDATA = "$Root\home"
. "$PSScriptRoot\common.ps1"
Set-StubMode $Mode -Also 'default'
$work = "$Root\work"; $certs = "$Root\certs"; $results = "$work\results"
New-Item -ItemType Directory -Force $results | Out-Null
$out = "$results\proxy.txt"; Remove-Item $out -ErrorAction SilentlyContinue
$proxyLog = "$work\proxy.log"
$bb = 'docker.io/library/busybox:1.36'
$reg = "${Ip}:5443"
function Row([string]$name, [bool]$ok, [string]$detail = '') {
  "PROXY $name $(if ($ok) { 'PASS' } else { 'FAIL' }) $detail".TrimEnd() | Tee-Object -FilePath $out -Append
}

# The user's environment: the engine gets it from the launcher at its start. The registry is reached directly (NO_PROXY).
$proxyUrl = "http://${Ip}:3128"
$vars = 'HTTP_PROXY', 'HTTPS_PROXY', 'NO_PROXY'
$env:HTTP_PROXY = $proxyUrl; $env:HTTPS_PROXY = $proxyUrl; $env:NO_PROXY = $Ip

# A client call (`podman-portable podman ...`) without the proxy variables, so the rows show what the engine's own environment
# gives (Podman applies http_proxy on the server); client-with-proxy-env covers a client that has them. Output in
# $script:o, exit code in $script:rc.
function Pod {
  $saved = @{}
  foreach ($v in $vars) { $saved[$v] = [Environment]::GetEnvironmentVariable($v); [Environment]::SetEnvironmentVariable($v, $null) }
  try { $script:o = (& $Exe podman @args 2>&1 | Out-String); $script:rc = $LASTEXITCODE }
  finally { foreach ($v in $vars) { [Environment]::SetEnvironmentVariable($v, $saved[$v]) } }
  Write-Host "--- podman $($args -join ' ') (exit $script:rc)"; Write-Host $script:o.TrimEnd()
}
function ProxyLines { if (Test-Path $proxyLog) { @(Get-Content $proxyLog -ErrorAction SilentlyContinue) } else { @() } }

# Configuration the engine reads: containers config, certs.d (<host>_<port> means <host>:<port>), the mirror.
$data = "$env:LOCALAPPDATA\podman-portable\instances\default"
$conf = "$data\config\containers"
New-Item -ItemType Directory -Force "$conf\certs.d\${Ip}_5443", "$conf\registries.conf.d" | Out-Null
Copy-Item "$certs\registry-ca.crt" "$conf\certs.d\${Ip}_5443\ca.crt"
@"
[[registry]]
prefix = "mirror.invalid"
location = "mirror.invalid"

[[registry.mirror]]
location = "${reg}/mirror"
"@ | Set-Content "$conf\registries.conf.d\60-ci-mirror.conf" -Encoding utf8NoBOM

Write-Host "proxy-test: user $env:USERNAME, mode $Mode, data folder $data, host $Ip"
& $Exe start
Write-Host "proxy-test: start exit $LASTEXITCODE"

# Controls
$code = & curl.exe -s -m 30 -o NUL -w '%{http_code}' -x $proxyUrl http://example.com 2>&1 | Out-String
Row 'ctl-proxy-from-host' ($code.Trim() -eq '200') "http $($code.Trim())"
$code = & curl.exe -s -m 30 --noproxy '*' --ssl-no-revoke --cacert "$certs\registry-ca.crt" -o NUL -w '%{http_code}' "https://${reg}/v2/" 2>&1 | Out-String
Row 'ctl-registry-tls' ($code.Trim() -eq '200') "http $($code.Trim())"
Pod load -i "$work\busybox.tar"
Pod image exists $bb
Row 'seed' ($rc -eq 0)
Pod run --rm --http-proxy=false $bb wget -T 10 -q -O /dev/null http://example.com
Row 'ctl-direct-blocked' ($rc -ne 0) "exit $rc"

# Feature rows
$n = (ProxyLines).Count
Pod pull docker.io/library/alpine:3.20
$seen = @(ProxyLines | Select-Object -Skip $n | Where-Object { $_ -match '^CONNECT registry-1\.docker\.io' }).Count -gt 0
Row 'pull-dockerio' ($rc -eq 0 -and $seen) "exit $rc, proxy saw registry-1.docker.io: $seen"

$ci = "${reg}/ci/busybox:1"
Pod tag $bb $ci; $ok = $rc -eq 0
Pod push $ci; $ok = $ok -and $rc -eq 0
Pod rmi $ci; $ok = $ok -and $rc -eq 0
Pod pull $ci; $ok = $ok -and $rc -eq 0
Row 'registry-push-pull' $ok

$mi = "${reg}/mirror/ci/busybox:1"
Pod tag $bb $mi; $ok = $rc -eq 0
Pod push $mi; $ok = $ok -and $rc -eq 0
Pod pull mirror.invalid/ci/busybox:1; $ok = $ok -and $rc -eq 0
Row 'mirror' $ok

Pod run --rm $bb env
Row 'container-proxy-env' ($rc -eq 0 -and $o -match '(?im)^http_proxy=' -and $o -match '(?im)^no_proxy=.*10\.0\.2\.2')

$n = (ProxyLines).Count
Pod run --rm $bb wget -T 20 -q -O /dev/null http://example.com
$seen = @(ProxyLines | Select-Object -Skip $n | Where-Object { $_ -match '^GET http://example\.com' }).Count -gt 0
Row 'container-fetch' ($rc -eq 0 -and $seen) "exit $rc, proxy saw the request: $seen"

$bd = "$work\build"; New-Item -ItemType Directory -Force $bd | Out-Null
"FROM $bb`nRUN env | grep -i _proxy`n" | Set-Content "$bd\Containerfile" -Encoding ascii
Pod build --no-cache --pull=never -t ci-build $bd
Row 'build-run-proxy' ($rc -eq 0 -and $o -match [regex]::Escape("${Ip}:3128")) "exit $rc"

# The engine restarts with the same environment; the config folder is applied again.
& $Exe stop
& $Exe start
$ok = $LASTEXITCODE -eq 0
Pod rmi mirror.invalid/ci/busybox:1; $ok = $ok -and $rc -eq 0
Pod pull mirror.invalid/ci/busybox:1; $ok = $ok -and $rc -eq 0
Pod rmi $ci; $ok = $ok -and $rc -eq 0
Pod pull $ci; $ok = $ok -and $rc -eq 0
Row 'restart' $ok

# Guard: the published port is reached without the proxy.
Pod run -d --name pub -p 18080:8080 $bb httpd -f -p 8080 -h /etc
$ok = $false
if ($rc -eq 0) {
  foreach ($i in 1..10) {
    $body = & curl.exe -s -m 10 --noproxy '*' http://127.0.0.1:18080/hostname 2>&1 | Out-String
    if ($LASTEXITCODE -eq 0 -and $body.Trim()) { $ok = $true; break }
    Start-Sleep -Seconds 2
  }
}
Row 'publish-with-proxy' $ok
Pod rm -f pub

# Guard: a client whose own environment has the proxy (as a user's has) still reaches the engine and runs a container.
$o2 = & $Exe podman run --rm $bb echo client-ok 2>&1 | Out-String; $rc2 = $LASTEXITCODE; Write-Host $o2.TrimEnd()
Row 'client-with-proxy-env' ($rc2 -eq 0 -and $o2 -match 'client-ok') "exit $rc2"

# Info: Docker clients get no engine environment.
$d = & $Exe docker run --rm $bb env 2>&1 | Out-String
"PROXY info-docker-run-env INFO $(($d -split "`n" | Where-Object { $_ -match '(?i)proxy' }) -join ' ')" | Tee-Object -FilePath $out -Append

& $Exe stop
