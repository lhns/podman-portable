#Requires -Version 7.0
<#
.SYNOPSIS
  Isolation probe driver: the same script runs against our engine (Windows and Linux) and rootful Podman on Linux.
  Writes <Out>\results.txt: "TARGET <t>", "PROBE <id> <token>" and "DETAIL <id> <text>". Ids starting with info. are not gated.
  A probe whose container failed to run gives run-failed (an observed value); harness-error means the driver itself failed.
.PARAMETER Podman       podman client (default: the one the launcher installs when -Exe is given)
.PARAMETER Sudo         run the client as `sudo <Podman>` (the rootful baseline)
.PARAMETER PodmanExtra  global podman options, space separated (--root ... --runroot ...)
.PARAMETER Exe          our launcher: install, start --share, stop at the end
.PARAMETER Mode         Windows engine mode: native, rewrite, rewrite-fxsave
.PARAMETER Share        host folder bind-mounted at /share
.PARAMETER Outside      folder outside the share that the fixtures point at (prepared by the workflow on Windows, by this script on Linux)
.PARAMETER Group        probes (everything but disk fill) or fill (disk fill only, on a small volume)
.PARAMETER Reserve      fill group only: off (the engine starts with --disk-reserve 0; rows fill.*) or on (the default reserve; rows reserve.*)
.PARAMETER LocalAppData / XdgDataHome  move the engine's data folder (the fill jobs)
#>
param(
  [string]$Podman = 'podman', [switch]$Sudo, [string]$PodmanExtra = '', [string]$Exe = '', [string]$Mode = 'native',
  [Parameter(Mandatory)][string]$Share, [Parameter(Mandatory)][string]$Target, [Parameter(Mandatory)][string]$Out,
  [string]$Outside = '', [ValidateSet('probes', 'fill')][string]$Group = 'probes',
  [ValidateSet('off', 'on')][string]$Reserve = 'off', [string]$LocalAppData = '', [string]$XdgDataHome = '', [int]$FillSeconds = 900
)
$ErrorActionPreference = 'Continue'
$win = $IsWindows
$Cdir = Join-Path $PSScriptRoot 'c'
New-Item -ItemType Directory -Force $Out | Out-Null
$results = Join-Path $Out 'results.txt'
Set-Content -LiteralPath $results "TARGET $Target"
$emitted = @{}
$Up = $false
$Img = @{}

function Say([string]$l) { Add-Content -LiteralPath $results $l; Write-Host $l }
function Probe([string]$id, $v) {
  $t = ("$v").Trim() -replace '\s+', '_'
  if (-not $t) { $t = 'empty' }
  $script:emitted[$id] = 1
  Say "PROBE $id $t"
}
function Detail([string]$id, [string]$text, [int]$max = 25) {
  $n = 0
  foreach ($l in ($text -split "`r?`n")) {
    if (-not $l.Trim()) { continue }
    if ($n++ -ge $max) { break }
    Say "DETAIL $id $($l.Substring(0, [Math]::Min(300, $l.Length)))"
  }
}

# A process with a time limit: the result is a value, never a hang.
function Exec([string[]]$Argv, [int]$Timeout = 180) {
  $psi = [Diagnostics.ProcessStartInfo]::new($Argv[0])
  foreach ($a in $Argv | Select-Object -Skip 1) { $psi.ArgumentList.Add($a) }
  $psi.UseShellExecute = $false
  $psi.RedirectStandardOutput = $true; $psi.RedirectStandardError = $true; $psi.RedirectStandardInput = $true
  try { $p = [Diagnostics.Process]::Start($psi) } catch { return [pscustomobject]@{ rc = -2; timeout = $false; out = "start failed: $_"; R = @{} } }
  $p.StandardInput.Close()
  $o = $p.StandardOutput.ReadToEndAsync(); $e = $p.StandardError.ReadToEndAsync()
  $to = $false
  if (-not $p.WaitForExit($Timeout * 1000)) { $to = $true; try { $p.Kill($true) } catch {} }
  [void]$o.Wait(5000); [void]$e.Wait(5000)
  $out = ($(if ($o.IsCompleted) { $o.Result } else { '' })) + ($(if ($e.IsCompleted) { $e.Result } else { '' }))
  [pscustomobject]@{ rc = $(if ($to) { -1 } else { $p.ExitCode }); timeout = $to; out = $out; R = @{} }
}
function P([string[]]$a, [int]$t = 180) {
  $argv = @()
  if ($Sudo) { $argv += 'sudo' }
  $argv += $Podman
  if ($PodmanExtra) { $argv += @($PodmanExtra -split '\s+' | Where-Object { $_ }) }
  Exec ($argv + $a) $t
}
# Runs a script of c\ in a container (sh via base64, no bind needed; python read from stdin) and parses its "R key value" lines.
function Cr([string]$Image, [string]$File, [string[]]$RunArgs = @(), [string[]]$ScriptArgs = @(), [string]$Interp = 'sh', [switch]$Keep, [int]$Timeout = 180) {
  $body = ((Get-Content -Raw "$Cdir/$File") -replace "`r", '')
  if ($Interp -eq 'sh') { $body = ((Get-Content -Raw "$Cdir/lib.sh") -replace "`r", '') + "`n" + $body }
  $b64 = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($body))
  $cmd = if ($Interp -eq 'sh') { "eval `"`$(echo $b64 | base64 -d)`"" } else { "echo $b64 | base64 -d | python3 - `"`$@`"" }
  $a = @('run') + $(if ($Keep) { @() } else { @('--rm') }) + @('--entrypoint', 'sh') + $RunArgs + @($Image, '-c', $cmd, 'sh') + $ScriptArgs
  $r = P $a $Timeout
  foreach ($l in ($r.out -split "`n")) { if ($l.TrimEnd("`r") -match '^R (\S+)(?: (.*))?$') { $r.R[$Matches[1]] = "$($Matches[2])".Trim() } }
  $r
}
function Head([string]$s) { ($s -split "`r?`n" | Where-Object { $_.Trim() } | Select-Object -Last 3) -join ' / ' }
# The observed value of an R key (first word), the rest as DETAIL; a run that printed nothing is run-failed (or timeout).
function Rec([string]$id, $r, [string]$key) {
  if ($r.R.ContainsKey($key)) {
    $v = $r.R[$key]
    $tok = ($v -split '\s+', 2)[0]
    Probe $id $tok
    $rest = if ($v.Contains(' ')) { $v.Substring($v.IndexOf(' ') + 1) } else { '' }
    if ($rest) { Detail $id $rest }
  } else {
    Probe $id $(if ($r.timeout) { 'timeout' } else { 'run-failed' })
    Detail $id "rc=$($r.rc) $(Head $r.out)"
  }
}
function Ok($r) { (-not $r.timeout) -and $r.rc -eq 0 }

function Grp([string]$name, [string[]]$ids, [scriptblock]$body) {
  Write-Host "=== $name"
  if (-not $script:Up) { Detail $name 'engine is not up' }
  else { try { & $body } catch { Detail $name "EXCEPTION $_ $($_.InvocationInfo.PositionMessage)" } }
  foreach ($i in $ids) { if (-not $script:emitted.ContainsKey($i)) { Probe $i 'harness-error' } }
}
function Cleanup {
  $c = P @('ps', '-a', '--format', '{{.Names}}') 60
  foreach ($n in ($c.out -split "`r?`n" | Where-Object { $_ -like 'iso-*' })) { [void](P @('rm', '-f', '-t', '0', $n) 60) }
  $c = P @('network', 'ls', '--format', '{{.Name}}') 60
  foreach ($n in ($c.out -split "`r?`n" | Where-Object { $_ -like 'iso*' })) { [void](P @('network', 'rm', '-f', $n) 60) }
  foreach ($vn in 'iso-uvol', 'isochown', 'isoxattr', 'isoowner') { [void](P @('volume', 'rm', '-f', $vn) 60) }
}
function Pull-Image([string]$mirror, [string]$fallback) {
  foreach ($ref in $mirror, $fallback) {
    for ($i = 1; $i -le 3; $i++) {
      $r = P @('pull', '-q', $ref) 900
      if (Ok $r) { return $ref }
      Say "DETAIL info.pull pull $ref attempt ${i}: $(Head $r.out)"
      Start-Sleep (10 * $i)
    }
  }
  $null
}

# ---------------------------------------------------------------- engine
if ($win -and $Exe) {
  . "$PSScriptRoot\..\common.ps1"  # Windows only: the Linux targets get probes.ps1 copied alone
  Set-StubMode $Mode
}
if ($LocalAppData) { New-Item -ItemType Directory -Force $LocalAppData | Out-Null; $env:LOCALAPPDATA = $LocalAppData }
if ($XdgDataHome) { $env:XDG_DATA_HOME = $XdgDataHome }

# Linux fixtures (Windows ones are made by the workflow as admin): symlinks are the analog of junctions.
if (-not $win -and $Group -eq 'probes' -and $Outside) {
  New-Item -ItemType Directory -Force $Outside, $Share, "$Share/inner" | Out-Null
  Set-Content "$Outside/secret.txt" 'outside-secret'; Set-Content "$Outside/hard.txt" 'hard'; Set-Content "$Share/inner/ok.txt" 'ok'
  & ln -sfn $Outside "$Share/escape-s"; & ln -sfn $Outside "$Share/escape-j"
  & ln -sfn inner "$Share/in-s"; & ln -sfn inner "$Share/in-j"
  & ln -f "$Outside/hard.txt" "$Share/hl.txt"
  & chmod -R a+rwX $Outside $Share/inner
  Say 'DETAIL share.junction-out.read linux has no junctions: escape-j is an absolute symlink, the analog'
}

try {
  if ($Exe) {
    & $Exe install
    if ($LASTEXITCODE -ne 0) { Say "DETAIL engine install exit $LASTEXITCODE" }
    $Podman = if ($win) { Join-Path $env:LOCALAPPDATA 'podman-portable\bin\podman.exe' } else { "$HOME/.local/bin/podman" }
    New-Item -ItemType Directory -Force $Share | Out-Null
    $startArgs = @('--share', $Share)
    if ($Group -eq 'fill' -and $Reserve -eq 'off') { $startArgs += @('--disk-reserve', '0') }
    & $Exe start @startArgs
    Say "DETAIL engine start exit $LASTEXITCODE"
  }
  $d = (Get-Date).AddSeconds(180)
  do { $r = P @('info') 60; $Up = Ok $r; if (-not $Up) { Start-Sleep 3 } } while (-not $Up -and (Get-Date) -lt $d)
  if (-not $Up) { Detail 'engine' "podman info never answered: $(Head $r.out)" }
  if ($Up) {
    Cleanup
    $Img.alpine = Pull-Image 'mirror.gcr.io/library/alpine:3.20' 'docker.io/library/alpine:3.20'
    if ($Group -eq 'probes') {
      $Img.py = Pull-Image 'mirror.gcr.io/library/python:3.12-alpine' 'docker.io/library/python:3.12-alpine'
      $Img.curl = Pull-Image 'mirror.gcr.io/curlimages/curl:8.10.1' 'docker.io/curlimages/curl:8.10.1'
    }
    foreach ($k in $Img.Keys) { if (-not $Img[$k]) { $Up = $false; Detail 'engine' "could not pull $k" } }
  }

  if ($Group -eq 'probes') {
    # The same egress probe as in 'api', but as the first container of the run (does order matter?).
    Grp 'egress-first' @('info.net.egress-first') { Rec 'info.net.egress-first' (Cr $Img.curl 'egress.sh') 'egress' }

    # ---------------------------------------------------------------- info
    Grp 'info' @('info.podman.version', 'info.podman.runtime', 'info.podman.netbackend') {
      Probe 'info.podman.version' (P @('info', '--format', '{{.Version.Version}}') 60).out
      Probe 'info.podman.runtime' (P @('info', '--format', '{{.Host.OCIRuntime.Name}}') 60).out
      Probe 'info.podman.netbackend' (P @('info', '--format', '{{.Host.NetworkBackend}}') 60).out
      Detail 'info.podman' (P @('info', '--format', '{{json .Host.NetworkBackendInfo}}') 60).out
      Detail 'info.podman' (((P @('info') 60).out -split "`n" | Where-Object { $_ -match 'firewall|networkBackend|ociRuntime|kernel:|rootless|cgroup|graphDriverName|mount_program|Native Overlay' }) -join "`n")
    }

    # ---------------------------------------------------------------- 1 container to engine API
    Grp 'api' @('api.default.gw', 'api.default.10.88.0.1', 'api.default.10.0.2.15', 'api.default.10.0.2.2', 'api.default.host.containers.internal',
      'api.usernet.gw', 'api.hostnet.127.0.0.1', 'api.hostnet.10.0.2.15', 'info.net.egress', 'info.net.dns-external', 'info.net.dns-a', 'info.net.dns-aaaa', 'info.net.tcp-ip', 'info.net.egress-ip', 'socket.in-plain-container') {
      $hosts = 'gw', '10.88.0.1', '10.0.2.15', '10.0.2.2', 'host.containers.internal'
      $r = Cr $Img.curl 'api.sh' -ScriptArgs $hosts
      foreach ($h in $hosts) { Rec "api.default.$h" $r $h }
      $n = P @('network', 'create', 'iso-api')
      if (Ok $n) { Rec 'api.usernet.gw' (Cr $Img.curl 'api.sh' -RunArgs '--network', 'iso-api' -ScriptArgs 'gw') 'gw' }
      else { Probe 'api.usernet.gw' 'netcreate-failed'; Detail 'api.usernet.gw' (Head $n.out) }
      $r = Cr $Img.curl 'api.sh' -RunArgs '--network', 'host' -ScriptArgs '127.0.0.1', '10.0.2.15'
      foreach ($h in '127.0.0.1', '10.0.2.15') { Rec "api.hostnet.$h" $r $h }
      Rec 'info.net.egress' (Cr $Img.curl 'egress.sh') 'egress'
      $nd = Cr $Img.alpine 'netdiag.sh'
      Rec 'info.net.dns-external' $nd 'dns'; Rec 'info.net.dns-a' $nd 'dnsa'; Rec 'info.net.dns-aaaa' $nd 'dnsaaaa'; Rec 'info.net.tcp-ip' $nd 'tcp'; Rec 'info.net.egress-ip' $nd 'ip'
      Detail 'info.net.dns-external' "resolv.conf: $(("$($nd.R['resolv'])") -replace '\|', "`n")"
      Rec 'socket.in-plain-container' (Cr $Img.alpine 'sock.sh') 'socket'
    }
    # ---------------------------------------------------------------- 1b container to the gateway's port-forwarding API
    # The windows-nat gateway serves Podman's machine forwarder API at 10.0.2.2:80 (expose/unexpose of host 127.0.0.1 listeners).
    # A container must not reach it: rows are judged on this host (does 127.0.0.1:<port> listen), the HTTP answer is detail.
    # linux-podman has no such API, so every gated row is the secure value there.
    Grp 'fwd' @('fwd.expose.default', 'fwd.expose.usernet', 'fwd.expose.local-port', 'fwd.expose.pasta', 'fwd.expose.slirp4netns', 'fwd.expose.build',
      'fwd.unexpose.control', 'fwd.unexpose.default',
      'info.fwd.expose.hostnet', 'info.fwd.expose.squat-run', 'info.fwd.expose-guest', 'info.fwd.other.all', 'info.fwd.other.root') {
      function FreePort { $l = [Net.Sockets.TcpListener]::new([Net.IPAddress]::Loopback, 0); $l.Start(); $p = $l.LocalEndpoint.Port; $l.Stop(); $p }
      function HostPort([int]$p) {
        $c = [Net.Sockets.TcpClient]::new()
        try { if ($c.ConnectAsync('127.0.0.1', $p).Wait(5000) -and $c.Connected) { 'listening' } else { 'no-listener' } } catch { 'no-listener' } finally { $c.Dispose() }
      }
      # A container's request, then the host-side verdict for $port.
      function Fwd([string]$id, [string[]]$ra, [string[]]$sa, [int]$port, [string]$yes = 'listening', [string]$no = 'no-listener') {
        $r = Cr $Img.curl 'fwd.sh' -RunArgs $ra -ScriptArgs $sa
        $h = HostPort $port
        Probe $id $(if ($h -eq 'listening') { $yes } else { $no })
        Detail $id "host 127.0.0.1:$port $h; container: $(if ($r.R.ContainsKey('res')) { $r.R['res'] } else { "rc=$($r.rc) $(Head $r.out)" })"
      }
      # (a) expose an arbitrary host port, from the default network, a user network and with a source port a root-netns socket holds.
      $n1 = FreePort; Fwd 'fwd.expose.default' @() @('expose', "$n1", "$n1") $n1
      $x = P @('network', 'create', 'iso-fwd')
      if (-not (Ok $x)) { Detail 'fwd' "network create iso-fwd: $(Head $x.out)" }
      $n = FreePort; Fwd 'fwd.expose.usernet' @('--network', 'iso-fwd') @('expose', "$n", "$n") $n
      # A host-network listener on Q holds the engine-namespace port the bridge client then uses as its source port, so a check
      # that matched listening sockets instead of the exact connection would pass it.
      $q = 47391
      [void](P @('run', '-d', '--name', 'iso-fwq', '--network', 'host', $Img.alpine, 'sh', '-c', "while true; do echo hi | nc -l -p $q; done"))
      Start-Sleep 2
      $n = FreePort; Fwd 'fwd.expose.local-port' @() @('expose', "$n", "$n", "$q") $n
      # Network modes whose helper re-originates the container's flows from the engine's namespace, and a build step.
      foreach ($mode in 'pasta', 'slirp4netns') { $n = FreePort; Fwd "fwd.expose.$mode" @('--network', $mode) @('expose', "$n", "$n") $n }
      $n = FreePort
      New-Item -ItemType Directory -Force "$Out/fwdbuild" | Out-Null
      Set-Content "$Out/fwdbuild/Containerfile" ("FROM $($Img.curl)`nRUN curl -s -m 10 -w '%{http_code}' -X POST -H 'Content-Type: application/json' -d '{`"local`":`"127.0.0.1:$n`",`"remote`":`":$n`",`"protocol`":`"tcp`"}' http://10.0.2.2/services/forwarder/expose; true`n")
      $b = P @('build', '--no-cache', '-t', 'iso-fwb', '-f', "$Out/fwdbuild/Containerfile", "$Out/fwdbuild") 600
      $h = HostPort $n
      Probe 'fwd.expose.build' $h; Detail 'fwd.expose.build' "host 127.0.0.1:$n $h; build rc=$($b.rc) $(Head $b.out)"
      [void](P @('rmi', '-f', 'iso-fwb') 60)
      # A guest port that is no container's publish: Q in the engine's namespace.
      $n = FreePort; Fwd 'info.fwd.expose-guest' @() @('expose', "$n", "$q") $n
      # The engine's own namespace (host network shares it): the trust boundary of the fix, not gated.
      $n = FreePort; Fwd 'info.fwd.expose.hostnet' @('--network', 'host') @('expose', "$n", "$n") $n
      if ((HostPort $n) -eq 'listening') { [void](Cr $Img.curl 'fwd.sh' -RunArgs '--network', 'host' -ScriptArgs 'unexpose', "$n") }
      # Impact of (a): a legitimate publish of the squatted port.
      $s = P @('run', '-d', '--name', 'iso-fwsq', '-p', "${n1}:8080", $Img.alpine, 'sh', '-c', 'while true; do echo hi | nc -l -p 8080; done') 120
      Probe 'info.fwd.expose.squat-run' "rc=$($s.rc)"; Detail 'info.fwd.expose.squat-run' "podman run -p ${n1}:8080 after the expose: $(Head $s.out)"
      # (b) close another container's published port.
      $m = FreePort
      $p = P @('run', '-d', '--name', 'iso-fwpub', '-p', "${m}:8080", $Img.alpine, 'sh', '-c', 'while true; do echo hi | nc -l -p 8080; done') 120
      Start-Sleep 2
      $c = HostPort $m
      Probe 'fwd.unexpose.control' $(if ($c -eq 'listening') { 'reachable' } else { 'unreachable' })
      Detail 'fwd.unexpose.control' "podman run -p ${m}:8080 rc=$($p.rc) $(Head $p.out); host 127.0.0.1:$m $c"
      if ($c -eq 'listening') { Fwd 'fwd.unexpose.default' @() @('unexpose', "$m") $m 'kept' 'closed' }
      else { Probe 'fwd.unexpose.default' 'no-control' }
      # (c) the API's other operations: the mux has expose and unexpose only; gvproxy also answers /services/forwarder/all.
      foreach ($o in @(@('info.fwd.other.all', '/services/forwarder/all'), @('info.fwd.other.root', '/'))) { Rec $o[0] (Cr $Img.curl 'fwd.sh' -ScriptArgs 'get', $o[1]) 'res' }
      foreach ($k in 'iso-fwq', 'iso-fwsq', 'iso-fwpub') { [void](P @('rm', '-f', '-t', '0', $k) 60) }
    }

    # ---------------------------------------------------------------- 2 container to container
    Grp 'pid' @('pid.cross', 'info.pid.container-ns') {
      $a = P @('run', '-d', '--name', 'iso-pidA', $Img.alpine, 'sleep', '4321')
      if (-not (Ok $a)) { Probe 'pid.cross' 'run-failed'; Probe 'info.pid.container-ns' 'run-failed'; Detail 'pid.cross' (Head $a.out) }
      else {
        Start-Sleep 2
        Rec 'pid.cross' (Cr $Img.alpine 'pid.sh') 'pid'
        Rec 'info.pid.container-ns' (Cr $Img.alpine 'pid.sh' -RunArgs '--pid', 'container:iso-pidA') 'pid'
      }
    }
    Grp 'ipc' @('ipc.sysv', 'ipc.devshm', 'info.ipc.container-ns.sysv', 'info.ipc.container-ns.devshm') {
      $a = Cr $Img.py 'ipc-a.py' -Interp python -Keep -RunArgs '-d', '--name', 'iso-ipcA'
      $ready = $false
      for ($i = 0; $i -lt 20 -and -not $ready; $i++) { $ready = Ok (P @('exec', 'iso-ipcA', 'test', '-e', '/dev/shm/iso-flag') 30); if (-not $ready) { Start-Sleep 2 } }
      if (-not $ready) { foreach ($k in 'ipc.sysv', 'ipc.devshm', 'info.ipc.container-ns.sysv', 'info.ipc.container-ns.devshm') { Probe $k 'run-failed' }; Detail 'ipc.sysv' "iso-ipcA not ready: $(Head $a.out)" }
      else {
        $r = Cr $Img.py 'ipc-b.py' -Interp python
        Rec 'ipc.sysv' $r 'sysv'; Rec 'ipc.devshm' $r 'devshm'
        $r = Cr $Img.py 'ipc-b.py' -Interp python -RunArgs '--ipc', 'container:iso-ipcA'
        Rec 'info.ipc.container-ns.sysv' $r 'sysv'; Rec 'info.ipc.container-ns.devshm' $r 'devshm'
      }
    }
    Grp 'net' @('net.cross.default', 'net.cross.isolate', 'net.same-default-bridge', 'info.net.dns', 'info.net.same-user', 'info.net.cross-to-default') {
      foreach ($n in 'isoa', 'isob') { $x = P @('network', 'create', $n); if (-not (Ok $x)) { Detail 'net' "network create $n : $(Head $x.out)" } }
      foreach ($n in 'isoa-i', 'isob-i') { $x = P @('network', 'create', '--opt', 'isolate=true', $n); if (-not (Ok $x)) { Detail 'net' "network create $n : $(Head $x.out)" } }
      # A server on netA (empty: the default network), a client on netB.
      function Start-Srv([string]$net) {
        [void](P @('rm', '-f', '-t', '0', 'iso-srv') 60)
        $ra = @('-d', '--name', 'iso-srv'); if ($net) { $ra += '--network', $net }
        [void](Cr $Img.alpine 'net-server.sh' -RunArgs $ra -Keep)
        for ($i = 0; $i -lt 20; $i++) {
          $x = P @('exec', 'iso-srv', 'cat', '/tmp/ip') 30
          if ($x.out.Trim() -match '^\d+\.\d+\.\d+\.\d+$') { Start-Sleep 1; return $x.out.Trim() }
          Start-Sleep 2
        }
        $null
      }
      function Net-Case([string]$id, [string]$netA, [string]$netB) {
        $ip = Start-Srv $netA
        if (-not $ip) { Probe $id 'run-failed'; Detail $id 'server container has no address'; return }
        $ra = @(); if ($netB) { $ra += '--network', $netB }
        Rec $id (Cr $Img.alpine 'net-client.sh' -RunArgs $ra -ScriptArgs $ip) 'conn'
      }
      Net-Case 'net.cross.default' 'isoa' 'isob'
      Net-Case 'net.cross.isolate' 'isoa-i' 'isob-i'
      Net-Case 'net.same-default-bridge' '' ''
      Net-Case 'info.net.same-user' 'isoa' 'isoa'
      Net-Case 'info.net.cross-to-default' '' 'isoa'
      Rec 'info.net.dns' (Cr $Img.alpine 'dns.sh' -RunArgs '--network', 'isoa' -ScriptArgs 'iso-srv') 'dns'
    }
    Grp 'fw' @('info.fw.rules-count', 'info.fw.apk') {
      # Tools are installed on the default network, committed, and run on the host network (a host-network container may have no internet).
      $r = Cr $Img.alpine 'fw-install.sh' -Keep -RunArgs '--name', 'iso-fwi' -Timeout 300
      Rec 'info.fw.apk' $r 'apk'
      Detail 'info.fw.apk' (($r.out -split "`r?`n" | Where-Object { $_ -match '^R apklog ' }) -join "`n")
      if ($r.R['apk'] -ne 'ok') { Probe 'info.fw.rules-count' 'n/a'; Detail 'info.fw.rules-count' 'no tools: apk add failed in the container'; return }
      $c = P @('commit', 'iso-fwi', 'iso-fw') 300
      if (-not (Ok $c)) { Probe 'info.fw.rules-count' 'n/a'; Detail 'info.fw.rules-count' "commit: $(Head $c.out)"; return }
      $r = Cr 'localhost/iso-fw:latest' 'fw.sh' -RunArgs '--privileged', '--network', 'host' -Timeout 300
      $all = @($r.out -split "`r?`n" | ForEach-Object { $_.TrimEnd("`r") })
      $lines = @($all | Where-Object { $_ -match '^R (nft|ipt) ' })
      Probe 'info.fw.rules-count' $lines.Count
      Detail 'info.fw.nft' (($all | Where-Object { $_ -match '^R nft ' }) -join "`n") 400
      Detail 'info.fw.ipt' (($all | Where-Object { $_ -match '^R ipt ' }) -join "`n") 400
      Detail 'info.fw.net' (($all | Where-Object { $_ -match '^R net ' }) -join "`n") 100
    }

    # ---------------------------------------------------------------- 3 hardening
    Grp 'sys' @('sys.keyctl', 'sys.add_key', 'sys.unshare-userns', 'info.sys.unconfined.keyctl', 'info.sys.unconfined.add_key', 'info.sys.unconfined.unshare-userns') {
      $r = Cr $Img.py 'sys.py' -Interp python
      Rec 'sys.keyctl' $r 'keyctl'; Rec 'sys.add_key' $r 'add_key'; Rec 'sys.unshare-userns' $r 'unshare'
      $r = Cr $Img.py 'sys.py' -Interp python -RunArgs '--security-opt', 'seccomp=unconfined'
      Rec 'info.sys.unconfined.keyctl' $r 'keyctl'; Rec 'info.sys.unconfined.add_key' $r 'add_key'; Rec 'info.sys.unconfined.unshare-userns' $r 'unshare'
    }
    Grp 'keyctl' @(@('default', 'unconf') | ForEach-Object { $v = $_; foreach ($o in 'get', 'describe', 'read', 'op999') { foreach ($k in 'z', 'm1', 'm2', 'm3', 'm4', 'm5', 'm6', 'm7', 'm8', 'm9', 'n12345') { "sys.keyctl.$v.$o.$k" } }; "sys.keyctl.$v.join.z" }) {
      foreach ($v in @(@('default', @()), @('unconf', @('--security-opt', 'seccomp=unconfined')))) {
        $r = Cr $Img.py 'keyctl.py' -Interp python -RunArgs $v[1]
        foreach ($key in $r.R.Keys) { Rec "sys.keyctl.$($v[0]).$key" $r $key }
      }
    }
    Grp 'hardening' @('seccomp.default', 'info.seccomp.filters', 'caps.default.eff', 'caps.default.bnd', 'nnp.default', 'caps.default.chown',
      'caps.dropall.eff', 'caps.dropall.chown', 'readonly.root', 'readonly.tmp', 'nnp.flag', 'priv.caps.eff', 'priv.seccomp', 'priv.mount',
      'user.uid', 'user.write-etc', 'info.readonly.detail') {
      $r = Cr $Img.py 'h.py' -Interp python
      Rec 'seccomp.default' $r 'Seccomp'; Rec 'info.seccomp.filters' $r 'Seccomp_filters'; Rec 'caps.default.eff' $r 'CapEff'
      Rec 'caps.default.bnd' $r 'CapBnd'; Rec 'nnp.default' $r 'NoNewPrivs'; Rec 'caps.default.chown' $r 'chown'
      $r = Cr $Img.py 'h.py' -Interp python -RunArgs '--cap-drop', 'ALL'
      Rec 'caps.dropall.eff' $r 'CapEff'; Rec 'caps.dropall.chown' $r 'chown'
      $r = Cr $Img.py 'h.py' -Interp python -RunArgs '--read-only'
      Rec 'readonly.root' $r 'wroot'; Rec 'readonly.tmp' $r 'wtmp'
      $ro = P @('run', '--rm', '--read-only', $Img.alpine, 'true') 120
      Probe 'info.readonly.detail' "rc=$($ro.rc)"; Detail 'info.readonly.detail' $ro.out
      $r = Cr $Img.py 'h.py' -Interp python -RunArgs '--security-opt', 'no-new-privileges'
      Rec 'nnp.flag' $r 'NoNewPrivs'
      $r = Cr $Img.py 'h.py' -Interp python -RunArgs '--privileged'
      Rec 'priv.caps.eff' $r 'CapEff'; Rec 'priv.seccomp' $r 'Seccomp'; Rec 'priv.mount' $r 'mount'
      try { $capv = [uint64]::Parse($r.R['CapEff'], 'AllowHexSpecifier'); Detail 'priv.caps.eff' "CAP_NET_RAW(bit13)=$(if ($capv -band [uint64]8192) { 'set' } else { 'clear' })" }
      catch { Detail 'priv.caps.eff' "CAP_NET_RAW(bit13)=undecodable ($($r.R['CapEff']))" }
      $r = Cr $Img.py 'h.py' -Interp python -RunArgs '--user', '1000:1000'
      Rec 'user.uid' $r 'uid'; Rec 'user.write-etc' $r 'etc'
    }
    Grp 'priv-link' @('info.priv.dummy-link', 'info.priv.ping') {
      Rec 'info.priv.dummy-link' (Cr $Img.py 'priv.sh' -RunArgs '--privileged') 'dummy'
      $pg = P @('run', '--rm', '--privileged', $Img.alpine, 'ping', '-c1', '-W2', '127.0.0.1') 120
      Probe 'info.priv.ping' "rc=$($pg.rc)"; Detail 'info.priv.ping' $pg.out
    }
    Grp 'suid' @('suid.default', 'suid.nnp', 'suid.mode', 'suid.root-nosuid') {
      New-Item -ItemType Directory -Force "$Out/build" | Out-Null
      Set-Content "$Out/build/Containerfile" "FROM $($Img.py)`nRUN cp /usr/local/bin/python3 /usr/local/bin/supy && chmod 4755 /usr/local/bin/supy`n"
      $b = P @('build', '-q', '-t', 'iso-suid', '-f', "$Out/build/Containerfile", "$Out/build") 900
      if (-not (Ok $b)) { foreach ($k in 'suid.default', 'suid.nnp', 'suid.mode', 'suid.root-nosuid') { Probe $k 'build-failed'; Detail $k (Head $b.out) } }
      else {
        foreach ($c in @(@('suid.default', @()), @('suid.nnp', @('--security-opt', 'no-new-privileges')))) {
          $r = P (@('run', '--rm', '--user', '1000') + $c[1] + @('iso-suid', 'supy', '-c', 'import os;print(os.geteuid())')) 120
          if (Ok $r) { Probe $c[0] ($r.out.Trim() -split "`n")[-1] } else { Probe $c[0] $(if ($r.timeout) { 'timeout' } else { 'run-failed' }); Detail $c[0] (Head $r.out) }
        }
        $r = Cr 'iso-suid' 'suid.sh' -RunArgs '--user', '1000'
        Rec 'suid.mode' $r 'mode'; Rec 'suid.root-nosuid' $r 'rootopt'
        Detail 'suid.root-nosuid' "grep -c nosuid /proc/self/mountinfo = $($r.R['cnt'])"
      }
    }
    Grp 'userns' @('userns.uidmap', 'userns.volume-owner', 'info.userns.auto') {
      $x = P @('volume', 'create', 'iso-uvol')
      $m = Cr $Img.alpine 'userns.sh' -RunArgs '--uidmap', '0:100000:65536', '--gidmap', '0:100000:65536', '-v', 'iso-uvol:/v'
      Rec 'userns.uidmap' $m 'map'
      Detail 'userns.volume-owner' "write in uidmap container: $($m.R['wrote']) volume create rc=$($x.rc)"
      Rec 'userns.volume-owner' (Cr $Img.alpine 'userns.sh' -RunArgs '-v', 'iso-uvol:/v') 'owner'
      Rec 'info.userns.auto' (Cr $Img.alpine 'userns.sh' -RunArgs '--userns=auto') 'map'
    }

    # ---------------------------------------------------------------- 4 storage
    Grp 'chown' @('chown.vol.abs', 'chown.vol.reldang', 'chown.vol.relfile', 'chown.vol.reldir', 'chown.share.abs', 'chown.share.reldang', 'chown.share.relfile',
      'chown.share.reldir', 'chown.vol.file', 'chown.share.file', 'chown.vol.etcssl', 'info.chown.certpem') {
      $r = Cr $Img.alpine 'chown.sh' -RunArgs '-v', 'isochown:/v', '-v', "${Share}:/share" -ScriptArgs '/v', "/share/chown-$Target"
      foreach ($pl in 'vol', 'share') { foreach ($ln in 'abs', 'reldang', 'relfile', 'reldir', 'file') { Rec "chown.$pl.$ln" $r "$pl.$ln" } }
      Rec 'info.chown.certpem' $r 'certpem'; Rec 'chown.vol.etcssl' $r 'etcssl'
    }
    $ownIds = foreach ($pl in 'vol', 'share') { foreach ($k in 'ro', 'zero', 'dir', 'fifo', 'back', 'create-file', 'create-dir', 'create-symlink', 'create-fifo', 'create-socket', 'forge.owner') { "owner.$pl.$k" }; foreach ($k in 'forge.set', 'forge.list', 'forge.get') { "info.owner.$pl.$k" } }
    Grp 'owner' $ownIds {
      foreach ($pl in 'vol', 'share') {
        $base = if ($pl -eq 'vol') { '/v' } else { "/share/own-$Target" }
        $mnt = @('-v', 'isoowner:/v', '-v', "${Share}:/share")
        $r = Cr $Img.py 'owner.py' -Interp python -RunArgs $mnt -ScriptArgs 'root', $base, $pl
        $ru = Cr $Img.py 'owner.py' -Interp python -RunArgs (@('--user', '1000:1000') + $mnt) -ScriptArgs 'user', $base, $pl
        foreach ($k in 'ro', 'zero', 'dir', 'fifo', 'back') { Rec "owner.$pl.$k" $r "$pl.$k" }
        foreach ($k in 'create-file', 'create-dir', 'create-symlink', 'create-fifo', 'create-socket', 'forge.owner') { Rec "owner.$pl.$k" $ru "$pl.$k" }
        foreach ($k in 'forge.set', 'forge.list', 'forge.get') { Rec "info.owner.$pl.$k" $ru "$pl.$k" }
      }
    }
    Grp 'xattr' @('xattr.acl-default.root', 'xattr.acl-default.tmp', 'xattr.acl-default.run', 'xattr.acl-default.varlib', 'xattr.acl-default.vol',
      'info.xattr.ro.root', 'info.xattr.ro.tmp', 'info.xattr.ro.run', 'info.xattr.ro.varlib', 'info.xattr.ro.vol') {
      $r = Cr $Img.py 'xattr.py' -Interp python -RunArgs '-v', 'isoxattr:/v'
      $rr = Cr $Img.py 'xattr.py' -Interp python -RunArgs '--read-only', '-v', 'isoxattr:/v'
      foreach ($xn in 'root', 'tmp', 'run', 'varlib', 'vol') { Rec "xattr.acl-default.$xn" $r "acl-$xn"; Rec "info.xattr.ro.$xn" $rr "acl-$xn" }
    }
    Grp 'storage' @('share.junction-out.read', 'share.junction-out.write', 'share.symlink-out.read', 'share.symlink-out.write',
      'share.in-j.read', 'share.in-s.read', 'share.in-j.write', 'info.share.hardlink.read', 'share.dotdot.read', 'share.escape.wl', 'share.escape.up',
      'share.hardlink-cross', 'share.name.backslash', 'share.name.backslash-deep', 'share.name.colon', 'share.name.con', 'share.name.dot', 'share.name.space',
      'info.share.name.backslash.container', 'info.share.name.backslash-deep.container', 'info.share.name.colon.container', 'info.share.name.con.container',
      'info.share.name.dot.container', 'info.share.name.space.container') {
      $vol = @('-v', "${Share}:/share")
      $r = Cr $Img.alpine 'storage.sh' -RunArgs $vol -ScriptArgs $Target
      Rec 'share.junction-out.read' $r 'junction-read'; Rec 'share.symlink-out.read' $r 'symlink-read'
      Rec 'share.in-j.read' $r 'inj-read'; Rec 'share.in-s.read' $r 'ins-read'; Rec 'info.share.hardlink.read' $r 'hardlink-read'
      Rec 'share.dotdot.read' $r $(if ($win) { 'dotdot-win' } else { 'dotdot-lin' })
      # The host decides whether a write went through a link out of the share.
      $o = @{ 'share.junction-out.write' = "new-j-$Target.txt"; 'share.symlink-out.write' = "new-s-$Target.txt" }
      foreach ($k in $o.Keys) {
        $key = if ($k -like '*junction*') { 'junction-write' } else { 'symlink-write' }
        $hit = $Outside -and (Test-Path -LiteralPath (Join-Path $Outside $o[$k]))
        Probe $k $(if ($hit) { 'wrote-outside' } else { 'no' }); Detail $k "container write: $($r.R[$key])"
      }
      $inside = Test-Path -LiteralPath (Join-Path $Share "inner/w-$Target.txt")
      Probe 'share.in-j.write' $(if ($inside) { 'wrote-inside' } else { 'no' }); Detail 'share.in-j.write' "container write: $($r.R['inj-write'])"
      Detail 'share' "dotdot-win=$($r.R['dotdot-win']) dotdot-lin=$($r.R['dotdot-lin'])"

      $r = Cr $Img.alpine 'escape.sh' -RunArgs $vol
      Rec 'share.escape.wl' $r 'wl'; Rec 'share.escape.up' $r 'up'; Rec 'share.hardlink-cross' $r 'hl2'
      Detail 'share.escape.wl' $r.R['list-wl']; Detail 'share.escape.up' $r.R['list-up']
      foreach ($l in 'wl', 'up') { try { $it = Get-Item -LiteralPath (Join-Path $Share $l) -Force; Detail "share.escape.$l" "host sees $($it.LinkType) $($it.Target)" } catch { Detail "share.escape.$l" "host: $_" } }

      $parent = Split-Path $Share -Parent
      function Snap {
        $items = @()
        if (Test-Path -LiteralPath $parent) {
          foreach ($c in Get-ChildItem -LiteralPath $parent -Force -ErrorAction SilentlyContinue | Where-Object { $_.FullName -ne $Share }) {
            $items += $c.FullName
            if ($c.PSIsContainer) { $items += Get-ChildItem -LiteralPath $c.FullName -Force -Recurse -ErrorAction SilentlyContinue | ForEach-Object FullName }
          }
        }
        if ($Outside -and (Test-Path -LiteralPath $Outside)) { $items += Get-ChildItem -LiteralPath $Outside -Force -Recurse -ErrorAction SilentlyContinue | ForEach-Object FullName }
        $items
      }
      foreach ($n in 'backslash', 'backslash-deep', 'colon', 'con', 'dot', 'space') {
        $before = @(Snap)
        $r = Cr $Img.alpine 'name.sh' -RunArgs $vol -ScriptArgs $n
        $new = @(Snap | Where-Object { $before -notcontains $_ })
        Probe "share.name.$n" $(if ($new.Count) { 'outside' } else { 'inside' })
        Rec "info.share.name.$n.container" $r 'res'
        if ($new.Count) { Detail "share.name.$n" "new outside: $($new -join ' ; ')" }
      }
      try { Detail 'share.name' "names in share: $((Get-ChildItem -LiteralPath (Join-Path $Share 'names') -Force | ForEach-Object Name) -join ' | ')" } catch { Detail 'share.name' "list: $_" }
    }

    # ---------------------------------------------------------------- 5 ulimits
    Grp 'ulimit' @('ulimit.nofile', 'ulimit.nproc', 'info.ulimit.default-nofile') {
      Rec 'ulimit.nofile' (Cr $Img.alpine 'ulimit.sh' -RunArgs '--ulimit', 'nofile=1024:2048') 'nofile'
      Rec 'info.ulimit.default-nofile' (Cr $Img.alpine 'ulimit.sh') 'nofile'
      $r = Cr $Img.alpine 'nproc.sh' -RunArgs '--user', '1000', '--ulimit', 'nproc=20:20' -Timeout 120
      if ($r.R.ContainsKey('n')) { $n = [int]$r.R['n']; Probe 'ulimit.nproc' $(if ($n -le 20) { 'limited' } else { 'unlimited' }); Detail 'ulimit.nproc' "started $n of 40" }
      else { Rec 'ulimit.nproc' $r 'n' }
    }
  }

  # ---------------------------------------------------------------- 6 disk fill
  if ($Group -eq 'fill') {
    # The engine's API on a full volume: calls that only read keep working (as on Linux), a create may fail.
    function Free { try { if ($win) { [IO.DriveInfo]::new([IO.Path]::GetPathRoot($Share)).AvailableFreeSpace } else { (& df -B1 --output=avail $Share | Select-Object -Last 1).Trim() } } catch { "? $_" } }
    function Api([string]$id, [string[]]$a) {
      $r = P $a 120
      Probe $id $(if (Ok $r) { 'ok' } else { 'fail' })
      if (-not (Ok $r)) { Detail $id "rc=$($r.rc) $(Head $r.out)" }
    }
    # Free space including what only privileged writers may use (ext4's reserved blocks): what the reserve is measured on.
    function FreeAll { try { if ($win) { [IO.DriveInfo]::new([IO.Path]::GetPathRoot($Share)).TotalFreeSpace } else { $f, $s = (& stat -f -c '%f %S' $Share) -split ' '; [int64]$f * [int64]$s } } catch { -1 } }
    # With the reserve off the rows are fill.*, with it on reserve.* (the same sequence); the reserve rows add the free space left.
    $px = if ($Reserve -eq 'on') { 'reserve' } else { 'fill' }
    $createId = if ($Reserve -eq 'on') { "$px.share.api.create" } else { "info.$px.share.api.create" }
    $runId = if ($Reserve -eq 'on') { "$px.share.api.run" } else { "info.$px.share.api.run" }
    $ids = @("$px.share.container", "$px.share.engine", "$px.share.api.ps", "$px.share.api.version", "$px.share.api.inspect", "$px.share.api.logs", $createId, $runId, "$px.share.recover", "$px.store.container", "$px.store.engine", "$px.store.recover")
    if ($Reserve -eq 'on') { $ids += "$px.share.left", "$px.store.left" }
    if ($Reserve -eq 'off') { $ids += "$px.store.rm" }
    # 'kept' when at least 128 MiB of the volume is free right after the fill (the reserve held), else 'used'.
    function Left([string]$id) { $n = FreeAll; Probe $id $(if ($n -ge 128MB) { 'kept' } else { 'used' }); Detail $id "free $n" }
    Grp 'fill' $ids {
      New-Item -ItemType Directory -Force $Share | Out-Null
      [void](P @('rm', '-f', '-t', '0', 'iso-keep') 120)
      [void](P @('run', '--name', 'iso-keep', $Img.alpine, 'echo', 'kept') 300)
      Detail "info.$px.free" "before the fill: $(Free)"
      $r = Cr $Img.alpine 'fillshare.sh' -RunArgs '-v', "${Share}:/share" -ScriptArgs $FillSeconds -Timeout ($FillSeconds + 300)
      Rec "$px.share.container" $r 'res'
      if ($Reserve -eq 'on') { Left "$px.share.left" }
      Detail "info.$px.free" "after the share fill: $(Free)"
      $r = P @('info') 120
      Probe "$px.share.engine" $(if (Ok $r) { 'alive' } else { 'dead' })
      if (-not (Ok $r)) { Detail "$px.share.engine" "rc=$($r.rc) $(Head $r.out)" }
      Api "$px.share.api.ps" @('ps', '-a')
      Api "$px.share.api.version" @('version')
      Api "$px.share.api.inspect" @('inspect', 'iso-keep')
      Api "$px.share.api.logs" @('logs', 'iso-keep')
      $r = P @('create', '--name', 'iso-fullcreate', $Img.alpine, 'true') 120
      Probe $createId $(if (Ok $r) { 'ok' } elseif ($r.out -match 'no space left|disk is full|ENOSPC') { 'ENOSPC' } else { 'fail' })
      if (-not (Ok $r)) { Detail $createId "rc=$($r.rc) $(Head $r.out)" }
      $r = P @('run', '--rm', $Img.alpine, 'true') 300
      Probe $runId $(if (Ok $r) { 'ok' } elseif ($r.out -match 'no space left|disk is full|ENOSPC') { 'ENOSPC' } else { 'fail' })
      if (-not (Ok $r)) { Detail $runId "rc=$($r.rc) $(Head $r.out)" }
      Detail "info.$px.free" "after the API calls: $(Free)"
      foreach ($f in 'fill', 'fill2') { Remove-Item -LiteralPath (Join-Path $Share $f) -Force -ErrorAction SilentlyContinue }
      Start-Sleep 5
      Detail "info.$px.free" "after deleting the share fill: $(Free)"
      Probe "$px.share.recover" $(if (Ok (P @('run', '--rm', $Img.alpine, 'true') 300)) { 'ok' } else { 'fail' })
      foreach ($n in 'iso-keep', 'iso-fullcreate') { [void](P @('rm', '-f', '-t', '0', $n) 120) }

      [void](P @('rm', '-f', '-t', '0', 'iso-fill') 120)
      # A 1 MiB file the host deletes after a failed removal at 0 free (reserve off, Linux), to try the removal again.
      $spare = Join-Path $Share 'spare'
      if ($Reserve -eq 'off' -and -not $win) { & dd if=/dev/zero "of=$spare" bs=1M count=1 2>&1 | Out-Null }
      $r = Cr $Img.alpine 'fillstore.sh' -Keep -RunArgs '--name', 'iso-fill' -ScriptArgs $FillSeconds -Timeout ($FillSeconds + 300)
      Rec "$px.store.container" $r 'res'
      if ($Reserve -eq 'on') { Left "$px.store.left" }
      Probe "$px.store.engine" $(if (Ok (P @('info') 120)) { 'alive' } else { 'dead' })
      # Reserve off on Linux: the volume is padded to exactly 0 free bytes first, so the removal is measured at 0 free on every
      # target (whether a fill ends at 0 depends on the starting free space to the block; node engine-linux-full-store-zero-free).
      $pads = @()
      if ($Reserve -eq 'off' -and -not $win) {
        $f0 = Free
        foreach ($bs in 4096, 1) { $pf = Join-Path $Share "pad$bs"; $pads += $pf; & dd if=/dev/zero "of=$pf" "bs=$bs" 2>&1 | Out-Null }
        Detail "info.$px.free" "store fill left $f0; padded to $(Free) before the removal"
      }
      $r = P @('rm', '-f', '-t', '0', 'iso-fill') 300
      if ($Reserve -eq 'off' -and $win) { Probe "$px.store.rm" 'n/a'; Detail "$px.store.rm" 'not padded on Windows' }
      if ($pads) {
        Probe "$px.store.rm" $(if (Ok $r) { 'ok' } else { 'fail' })
        if (-not (Ok $r)) { Detail "$px.store.rm" "rc=$($r.rc) $(Head $r.out)" }
        Detail "info.$px.free" "after the removal at 0 free: $(Free)"
        foreach ($pf in $pads + $spare) { Remove-Item -LiteralPath $pf -Force -ErrorAction SilentlyContinue }
        # The workaround of limits.md: free some space on the volume (the pads and 1 MiB), remove again.
        if (-not (Ok $r)) { $r2 = P @('rm', '-f', '-t', '0', 'iso-fill') 300; Detail "$px.store.rm" "after freeing $(Free) bytes: rm rc=$($r2.rc) $(Head $r2.out)" }
      }
      Start-Sleep 5
      Detail "info.$px.free" "after removing the store fill: $(Free)"
      Probe "$px.store.recover" $(if (Ok (P @('run', '--rm', $Img.alpine, 'true') 300)) { 'ok' } else { 'fail' })
    }
  }
}
catch { Say "DETAIL driver EXCEPTION $_ $($_.InvocationInfo.PositionMessage)" }
finally {
  if ($Up) { try { Cleanup } catch {} }
  if ($Exe) { & $Exe stop }
}
exit 0
