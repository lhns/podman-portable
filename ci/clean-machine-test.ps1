<#
.SYNOPSIS
  The "clean machine" test, run as a fresh standard user (run-as-standard-user.ps1): the single exe starts the engine,
  the stock podman client and the docker CLI use it, the zip's launcher reaches the same engine, uninstall refuses while it runs.
.PARAMETER Exe     podman-portable.exe with the payload embedded
.PARAMETER Zip     podman-portable-<version>.zip (launcher without payload, payload beside it)
.PARAMETER Podman  podman.exe, the stock remote client
.PARAMETER Docker  docker.exe
#>
param([Parameter(Mandatory)][string]$Exe, [Parameter(Mandatory)][string]$Zip, [Parameter(Mandatory)][string]$Podman, [Parameter(Mandatory)][string]$Docker)
$ErrorActionPreference = 'Continue'
$img = 'mirror.gcr.io/library/alpine:3.20'
$script:Tag = 'clean-machine'
. "$PSScriptRoot\common.ps1"
# Evidence of a hang (tech tree: ci-clean-machine-hang-evidence): every engine this script starts writes the stacks of its
# goroutines to its log folder once it has run for 300 s, longer than any engine here lives in a passing run (about 100 s).
# The ci workflow uploads that folder when the job fails.
$env:RUNSC_HANG_DUMP = (Join-Path $env:LOCALAPPDATA 'podman-portable\instances\default\logs\runsc-hang-dump.txt') + ':20'
function Memory([string]$when) {
  $all = Get-CimInstance Win32_Process
  $root = Engines | Select-Object -First 1
  if (-not $root) { return }
  $ids = [System.Collections.Generic.HashSet[uint32]]::new(); [void]$ids.Add($root.ProcessId)
  do { $n = $ids.Count; foreach ($p in $all) { if ($ids.Contains($p.ParentProcessId)) { [void]$ids.Add($p.ProcessId) } } } while ($ids.Count -ne $n)
  $m = $all | Where-Object { $ids.Contains($_.ProcessId) } | Measure-Object -Property WorkingSetSize -Sum
  $priv = (Get-Process -Id ([int[]]$ids) -ErrorAction SilentlyContinue | Measure-Object -Property PrivateMemorySize64 -Sum).Sum
  Write-Host "clean-machine: MEMORY $when"
  Get-Process -Id ([int[]]$ids) -ErrorAction SilentlyContinue | Sort-Object WorkingSet64 -Descending |
    ForEach-Object { "clean-machine: MEMORY   {0,-14} pid {1,6}  working set {2,8:N0} MB  private {3,8:N0} MB  peak WS {4,8:N0} MB  paged {5,6:N0} MB" -f $_.ProcessName, $_.Id, ($_.WorkingSet64 / 1MB), ($_.PrivateMemorySize64 / 1MB), ($_.PeakWorkingSet64 / 1MB), ($_.PagedMemorySize64 / 1MB) } | Write-Host
  Write-Host ("clean-machine: MEMORY total {0} processes of the engine, working set {1:N0} MB, private {2:N0} MB" -f $m.Count, ($m.Sum / 1MB), ($priv / 1MB))
}

Write-Host "clean-machine: user $env:USERNAME, profile $env:USERPROFILE, exe $((Get-Item $Exe).Length / 1MB) MB"
$zipDir = Join-Path $env:USERPROFILE 'zip'
Add-Type -AssemblyName System.IO.Compression.FileSystem
[IO.Compression.ZipFile]::ExtractToDirectory($Zip, $zipDir)
$zexe = Join-Path $zipDir 'podman-portable.exe'
Get-ChildItem $zipDir | ForEach-Object { "{0,14:N0}  {1}" -f $_.Length, $_.Name }

try {
  Step 'launcher starts, engine not running'
  $sw = [Diagnostics.Stopwatch]::StartNew()
  $o = Pp $Exe @('status'); $sw.Stop()
  Write-Host "clean-machine: status of the 400 MB exe took $($sw.ElapsedMilliseconds) ms (first launch)"
  if ($LASTEXITCODE -ne 1) { Fail "status exit $LASTEXITCODE, want 1 (not running)" }

  Step 'start (first run unpacks)'
  $sw = [Diagnostics.Stopwatch]::StartNew()
  $o = Pp $Exe @('start')
  Write-Host "clean-machine: start took $([int]$sw.Elapsed.TotalSeconds) s including the unpack"
  if ($LASTEXITCODE -ne 0) { Fail "start exit $LASTEXITCODE" }
  if ((Engines).Count -ne 1) { Fail "$((Engines).Count) engines after start, want 1" }
  $o = Pp $Exe @('status')
  if ($LASTEXITCODE -ne 0) { Fail 'status: not running after start' }

  Step 'second start attaches to the running engine'
  $o = Pp $Exe @('start')
  if ($LASTEXITCODE -ne 0 -or $o -notmatch 'already runs') { Fail "second start: exit $LASTEXITCODE, output lacks 'already runs'" }
  if ((Engines).Count -ne 1) { Fail "$((Engines).Count) engines after second start, want 1" }

  Memory 'engine just started, no container yet'
  Step 'stock podman client through the printed connection line'
  & $Podman --version
  $st = Pp $Exe @('status')
  $line = ConnectionArgs $st
  Write-Host "clean-machine: connection line: podman $line"
  Invoke-Expression "& '$Podman' $line"
  if ($LASTEXITCODE -ne 0) { Fail 'podman system connection add' }
  & $Podman system connection list
  & $Podman version
  if ($LASTEXITCODE -ne 0) { Fail 'podman version' }
  # A cold pull on the fresh store: it took 370 s before the store was mounted cache=watched, 71 s after (gvisor-windows results 2t).
  $sw = [Diagnostics.Stopwatch]::StartNew()
  & $Podman run --rm docker.io/library/debian:latest true
  $cold = [int]$sw.Elapsed.TotalSeconds
  Write-Host "clean-machine: COLDPULL docker.io/library/debian:latest on a fresh store: $cold s (limit 300 s)"
  if ($LASTEXITCODE -ne 0) { Fail 'cold run of debian:latest' }
  if ($cold -gt 300) { Fail "cold pull of debian:latest took $cold s, limit 300 s" }
  $out = & $Podman run --rm $img echo ok
  Write-Host "podman run output: $out"
  if ($LASTEXITCODE -ne 0 -or ($out | Select-Object -Last 1) -ne 'ok') { Fail 'podman run --rm alpine echo ok' }
  Memory 'after the first container'
  # What the Sentry says about its memory (the guest's /proc/meminfo) and what the host's memory file holds.
  & $Podman run --rm $img sh -c 'head -8 /proc/meminfo'
  Start-Sleep 30
  Memory 'idle, 30 s later'
  # The socket URL works whatever the client's current drive is.
  & subst X: "$env:USERPROFILE"
  Push-Location 'X:\'
  & $Podman version --format '{{.Server.Version}}'
  if ($LASTEXITCODE -ne 0) { Fail 'podman version from another current drive' }
  Pop-Location
  & subst X: /D

  Step 'docker CLI over the pipe'
  if ($st -match 'DOCKER_HOST=(npipe:\S+)') { $env:DOCKER_HOST = $Matches[1] } else { Fail 'status prints no DOCKER_HOST' }
  Write-Host "clean-machine: DOCKER_HOST=$env:DOCKER_HOST"
  & $Docker version
  if ($LASTEXITCODE -ne 0) { Fail 'docker version' }
  $out = & $Docker run --rm $img echo ok
  Write-Host "docker run output: $out"
  if ($LASTEXITCODE -ne 0 -or ($out | Select-Object -Last 1) -ne 'ok') { Fail 'docker run --rm alpine echo ok' }

  Step 'the zip launcher reaches the same engine'
  $o = Pp $zexe @('start')
  if ($LASTEXITCODE -ne 0 -or $o -notmatch 'already runs') { Fail "zip start: exit $LASTEXITCODE, output lacks 'already runs'" }
  $o = Pp $zexe @('status')
  if ($LASTEXITCODE -ne 0) { Fail 'zip status: not running' }
  if ((Engines).Count -ne 1) { Fail "$((Engines).Count) engines after the zip start, want 1" }

  Step 'uninstall refuses while the engine runs'
  $o = Pp $Exe @('uninstall')
  if ($LASTEXITCODE -eq 0) { Fail 'uninstall succeeded while the engine runs' }
  if ((Engines).Count -ne 1) { Fail 'engine gone after uninstall attempt' }

  Step 'stop from the other copy'
  $o = Pp $zexe @('stop')
  if ($LASTEXITCODE -ne 0) { Fail "stop exit $LASTEXITCODE" }
  if ((Engines).Count -ne 0) { Fail 'engine still running after stop' }
  $o = Pp $Exe @('status')
  if ($LASTEXITCODE -eq 0) { Fail 'status says running after stop' }

  Step 'start from the zip (payload beside the launcher), run, stop from the single exe'
  $o = Pp $zexe @('start')
  if ($LASTEXITCODE -ne 0) { Fail "zip start exit $LASTEXITCODE" }
  $out = & $Podman run --rm $img echo ok
  Write-Host "podman run output: $out"
  if ($LASTEXITCODE -ne 0 -or ($out | Select-Object -Last 1) -ne 'ok') { Fail 'podman run through the zip-started engine' }
  $o = Pp $Exe @('start')
  if ($LASTEXITCODE -ne 0 -or $o -notmatch 'already runs') { Fail "exe start after zip start: exit $LASTEXITCODE, output lacks 'already runs'" }
  $o = Pp $Exe @('stop')
  if ($LASTEXITCODE -ne 0) { Fail "second stop exit $LASTEXITCODE" }
  if ((Engines).Count -ne 0) { Fail 'engine still running after the second stop' }

  Step 'install: the launcher as podman and docker; the first client call starts the engine'
  $o = Pp $Exe @('install')
  if ($LASTEXITCODE -ne 0) { Fail "install exit $LASTEXITCODE" }
  $bin = Join-Path $env:LOCALAPPDATA 'podman-portable\bin'
  foreach ($n in 'podman-portable', 'podman', 'docker') { if (-not (Test-Path "$bin\$n.exe")) { Fail "install: $n.exe missing" } }
  if ((Engines).Count -ne 0) { Fail 'engine running before the first client call' }
  $errf = New-TemporaryFile
  $out = (& "$bin\podman.exe" version --format '{{.Server.Version}}' 2>$errf | Out-String).Trim()
  $err = Get-Content $errf -Raw
  Write-Host "clean-machine: wrapped podman: stdout [$out], stderr [$($err.Trim())]"
  if ($out -ne '6.2.0') { Fail "wrapped podman: stdout is [$out], want exactly 6.2.0" }
  if (@($err -split "`n" | Where-Object { $_.Trim() }).Count -ne 1 -or $err -notmatch 'starting the engine') { Fail 'the auto-start must print exactly one line on stderr' }
  if ((Engines).Count -ne 1) { Fail "$((Engines).Count) engines after the first client call, want 1" }
  & "$bin\podman.exe" run --rm $img sh -c 'exit 42'
  if ($LASTEXITCODE -ne 42) { Fail "wrapped podman: exit code $LASTEXITCODE, want 42" }
  $out = 'hi' | & "$bin\podman.exe" run -i --rm $img cat
  if ("$out" -ne 'hi') { Fail "wrapped podman: stdin not passed through (got [$out])" }
  $j = (& "$bin\podman.exe" ps -a --format json | Out-String)
  try { $null = $j | ConvertFrom-Json } catch { Fail "podman ps --format json does not parse: $j" }
  & "$bin\docker.exe" compose version
  if ($LASTEXITCODE -ne 0) { Fail 'wrapped docker compose version' }
  $out = & "$bin\docker.exe" run --rm $img echo ok
  if ($LASTEXITCODE -ne 0 -or ($out | Select-Object -Last 1) -ne 'ok') { Fail 'wrapped docker run --rm alpine echo ok' }
  # Smoke tests: run --init, a pod with two containers, save and load of an image.
  $pm = "$bin\podman.exe"
  $o = (& $pm run --init --rm $img echo init-ok 2>&1 | Out-String); Write-Host $o
  if ($LASTEXITCODE -ne 0 -or $o -notmatch 'init-ok') { Fail 'smoke: run --init' }
  & $pm pod create --name smokepod | Out-Null
  & $pm run -d --pod smokepod --name smoke-a $img sleep 120 | Out-Null
  & $pm run -d --pod smokepod --name smoke-b $img sleep 120 | Out-Null
  $names = (& $pm ps --filter pod=smokepod --filter status=running --format '{{.Names}}' | Out-String)
  Write-Host "clean-machine: pod members: $($names -replace '\s+', ' ')"
  if ($names -notmatch 'smoke-a' -or $names -notmatch 'smoke-b') { Fail 'smoke: both pod containers running' }
  & $pm pod rm -f smokepod | Out-Null
  if ($LASTEXITCODE -ne 0) { Fail 'smoke: pod rm' }
  $tar = Join-Path $env:TEMP 'smoke-image.tar'
  & $pm tag $img localhost/smoke:1
  & $pm save -o $tar localhost/smoke:1
  if ($LASTEXITCODE -ne 0 -or -not (Test-Path $tar) -or (Get-Item $tar).Length -lt 1MB) { Fail 'smoke: podman save' }
  & $pm rmi localhost/smoke:1 | Out-Null
  & $pm load -i $tar
  if ($LASTEXITCODE -ne 0) { Fail 'smoke: podman load' }
  $o = (& $pm run --rm localhost/smoke:1 echo loaded-ok 2>&1 | Out-String)
  if ($LASTEXITCODE -ne 0 -or $o -notmatch 'loaded-ok') { Fail 'smoke: run the loaded image' }
  & $pm rmi localhost/smoke:1 | Out-Null
  Remove-Item $tar -ErrorAction SilentlyContinue
  # A foreign architecture needs binfmt_misc, which the Sentry lacks: expected to fail; printed, never fatal.
  $o = (& $pm run --platform linux/arm64 --rm $img uname -m 2>&1 | Out-String)
  Write-Host ("clean-machine: ARM64 podman run --platform linux/arm64 alpine uname -m: exit ${LASTEXITCODE}: " + ($o -replace '\s+', ' ').Trim())
  # API latency: 100 wrapped `podman version` calls (each a launcher start, the relay to the pipe, one API round trip).
  foreach ($case in @(@('wrapped', "$bin\podman.exe"), @('stock', $Podman))) {
    $ms = 1..100 | ForEach-Object { $sw = [Diagnostics.Stopwatch]::StartNew(); & $case[1] version --format '{{.Server.Version}}' 2>&1 | Out-Null; if ($LASTEXITCODE -ne 0) { Fail "latency call failed" }; $sw.Elapsed.TotalMilliseconds }
    $s = $ms | Sort-Object
    Write-Host ("clean-machine: LATENCY {0}: 100 calls, mean {1:N0} ms, median {2:N0} ms, p95 {3:N0} ms, min {4:N0} ms, max {5:N0} ms" -f $case[0], ($ms | Measure-Object -Average).Average, $s[50], $s[94], $s[0], $s[99])
  }
  # Short names outside the image's alias file resolve to docker.io, with and without a tty flag (ADR 0005).
  $o = (& "$bin\docker.exe" run --rm postgres:16-alpine postgres --version 2>&1 | Out-String); Write-Host $o
  if ($LASTEXITCODE -ne 0 -or $o -notmatch 'postgres \(PostgreSQL\) 16') { Fail 'short name: docker run postgres:16-alpine' }
  $o = (& "$bin\docker.exe" run -t --rm postgres:16-alpine postgres --version 2>&1 | Out-String); Write-Host $o
  if ($LASTEXITCODE -ne 0 -or $o -notmatch 'postgres \(PostgreSQL\) 16') { Fail 'short name: docker run -t postgres:16-alpine' }
  $o = (& "$bin\podman.exe" pull redis 2>&1 | Out-String); Write-Host $o
  if ($LASTEXITCODE -ne 0) { Fail 'short name: podman pull redis' }
  $o = (& "$bin\podman.exe" run -t --rm redis redis-server --version 2>&1 | Out-String); Write-Host $o
  if ($LASTEXITCODE -ne 0 -or $o -notmatch 'Redis server') { Fail 'short name: podman run -t redis' }
  $o = Pp $Exe @('podman', '--version')
  if ($o -notmatch '6\.2\.0') { Fail 'podman-portable podman --version' }
  $o = Pp $Exe @('stop')
  if ($LASTEXITCODE -ne 0) { Fail "final stop exit $LASTEXITCODE" }
}
finally {
  Pp $Exe @('stop') | Out-Null
  Pp $Exe @('logs', '-n', '40') | Out-Null
}
Step 'uninstall after stop removes the unpacked files, keeps the data'
$o = Pp $Exe @('uninstall')
if ($LASTEXITCODE -ne 0) { Fail "uninstall exit $LASTEXITCODE" }
if (Get-ChildItem (Join-Path $env:LOCALAPPDATA 'podman-portable') -Directory | Where-Object Name -ne 'instances') { Fail 'unpacked files still there' }
if (-not (Test-Path (Join-Path $env:LOCALAPPDATA 'podman-portable\instances\default\storage'))) { Fail 'data folder gone without --purge-data' }
Fail 'probe: forced failure to see the log artifact'
if ($script:failed) { exit 1 }
Write-Host 'clean-machine: OK'
exit 0
