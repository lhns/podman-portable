# Runs as the standard CI user: starts the engine with the launcher and runs the Podman acceptance of the pinned
# gvisor-windows checkout (test/e2e/podman-acceptance/run.ps1, the 10 steps) against it.
param([Parameter(Mandatory)][string]$Root, [Parameter(Mandatory)][string]$Exe, [Parameter(Mandatory)][string]$Gvisor,
  [string]$FsMode = 'native', [string]$Only = 'all')
$ErrorActionPreference = 'Continue'
. "$PSScriptRoot\common.ps1"
# Engine settings of the platform under test (gvisor-windows ADR 0020); the launcher passes its environment on to runsc.exe.
switch ($FsMode) {
  'native' { $env:WINSTUB_FSMODE = 'native' }
  'rewrite' { $env:WINSTUB_FSMODE = 'rewrite'; $env:WINSTUB_KEEP_AVX512 = '1' }
  'rewrite-fxsave' { $env:WINSTUB_FSMODE = 'rewrite'; $env:WINSTUB_FPMODE = 'fxsave' }
  'default' { }
  default { throw "unknown mode $FsMode" }
}
"fsmode=$FsMode WINSTUB_FSMODE=$env:WINSTUB_FSMODE WINSTUB_KEEP_AVX512=$env:WINSTUB_KEEP_AVX512"
$work = "$Root\std"; $results = "$work\results"; New-Item -ItemType Directory -Force $work, "$work\share", $results | Out-Null
# Checks besides the harness's 10 steps: one "EXTRA <name> PASS|FAIL" line each in results\extra.txt, which the workflow requires.
function Extra([string]$name, [bool]$ok) { "EXTRA $name $(if ($ok) { 'PASS' } else { 'FAIL' })" | Tee-Object -FilePath "$results\extra.txt" -Append }
# The clients are the launcher's own, called by their names: podman.exe and docker.exe are the launcher under those names
# (`install` for the single exe; hard links beside the exe for the zip, whose payload sits next to it).
$exeDir = Split-Path $Exe
if (Test-Path "$exeDir\payload.json") {
  foreach ($n in 'podman', 'docker') { New-Item -ItemType HardLink -Path "$exeDir\$n.exe" -Target $Exe | Out-Null }
  $podman = "$exeDir\podman.exe"; $docker = "$exeDir\docker.exe"
} else {
  & $Exe install
  if ($LASTEXITCODE -ne 0) { throw 'install failed' }
  $podman = "$env:LOCALAPPDATA\podman-portable\bin\podman.exe"; $docker = "$env:LOCALAPPDATA\podman-portable\bin\docker.exe"
}
$ctl = "$work\engine-ctl.ps1"
@"
param([string]`$Action = 'start')
if (`$Action -eq 'restart') { & '$Exe' stop; & '$Exe' start --share '$work\share' }
else { & '$Exe' `$Action }
"@ | Set-Content $ctl
$start = Get-Date
& $Exe start --share "$work\share"
$rc = $LASTEXITCODE
"start took $([int]((Get-Date) - $start).TotalSeconds) s (exit $rc)"
Extra 'launcher-start' ($rc -eq 0)
$status = & $Exe status | Out-String
$status
$line = ConnectionArgs $status
$pipe = if ($status -match 'DOCKER_HOST=npipe:////\./pipe/(\S+)') { $Matches[1] } else { throw "status prints no pipe" }
$url = ($line.Trim() -split " ")[-1]
$graph = & $podman info --format '{{.Store.GraphDriverName}}: {{.Store.GraphStatus}}'
"graph: $graph"
Extra 'native-overlay-diff' ("$graph" -match 'Native Overlay Diff:\s*true')
# The wrapped client's stdout is the client's alone: `ps --format json` must parse.
$pre = 'mirror.gcr.io/library/alpine:3.20'
& $podman run -d --name jsoncheck $pre sleep 120 | Out-Null
$j = (& $podman ps -a --format json | Out-String)
try { $ps = $j | ConvertFrom-Json; $jsonOk = [bool](@($ps) | Where-Object { "$($_.Names)" -match 'jsoncheck' }) } catch { $jsonOk = $false }
Extra 'ps-format-json' $jsonOk
& $podman rm -f jsoncheck | Out-Null
# docker compose hands Windows paths to the engine's Docker API untranslated (the podman client translates its own -v): a
# long-syntax bind of a folder under the share must reach the container.
$cb = "$work\share\composebind"; New-Item -ItemType Directory -Force $cb | Out-Null
[IO.File]::WriteAllText("$cb\x.txt", "bind-ok`n")
"services:`n  c:`n    image: $pre`n    command: [cat, /m/x.txt]`n    volumes:`n      - {type: bind, source: '$cb', target: /m}`n" | Set-Content "$work\composebind.yaml" -Encoding ascii
$o = & $docker compose -p accbind -f "$work\composebind.yaml" run --rm -T c 2>&1 | Out-String; $o
Extra 'compose-bind-windows-path' ($LASTEXITCODE -eq 0 -and $o -match 'bind-ok')
# A non-root container user writes into a folder Windows made and runs a script Windows wrote; a mode it sets itself is kept.
[IO.File]::WriteAllText("$cb\run.sh", "#!/bin/sh`necho script-ok`n")
$o = & $docker run --rm --user 1000:1000 -v "${cb}:/m" $pre sh -c 'echo u > /m/u.txt && /m/run.sh && umask 077 && rm -f /m/p && touch /m/p && stat -c %a /m/p' 2>&1 | Out-String; $o
Extra 'share-non-root' ($LASTEXITCODE -eq 0 -and $o -match 'script-ok' -and $o -match '(?m)^600\s*$' -and (Test-Path "$cb\u.txt"))
# A container that mounts the Docker socket reaches the engine's API (Testcontainers' Ryuk, docker-in-docker clients; ADR 0012).
$curl = 'mirror.gcr.io/curlimages/curl:8.10.1'
& $podman pull $curl | Out-Null
$o = & $docker run --rm --user 0 -v /var/run/docker.sock:/var/run/docker.sock --entrypoint sh $curl -c 'curl -sS --unix-socket /var/run/docker.sock http://d/_ping; echo; curl -sS --unix-socket /var/run/docker.sock "http://d/containers/json?all=true"' 2>&1 | Out-String; $o
Extra 'docker-socket-mount' ($LASTEXITCODE -eq 0 -and $o -match '(?m)^OK\s*$' -and $o -match '\[')
# Probe (information only, not required): does the engine's unauthenticated API on TCP 8888 answer a container that does NOT mount the socket?
$o = & $docker run --rm --user 0 --entrypoint sh $curl -c 'gw=$(ip route | awk "/default/{print \$3}"); echo "default gateway: $gw"; ip -4 addr | grep inet; for h in $gw 10.88.0.1 10.0.2.15 10.0.2.2; do echo "probe $h: [$(curl -s -m 5 http://$h:8888/_ping)] rc=$?"; done' 2>&1 | Out-String; $o
Extra 'probe-api-tcp8888-reachable-from-container' ($o -match 'probe \S+: \[OK\]')
$steps = if ($Only -and $Only -ne 'all') { [int[]]($Only -split "[, ]+" | Where-Object { $_ }) } else { 1..10 }
& "$Gvisor\test\e2e\podman-acceptance\run.ps1" -Podman $podman -Docker $docker -PodmanUrl $url -Pipe $pipe -ShareDir "$work\share" `
  -Only $steps -EngineCtl $ctl -TtyDrive "$Root\bin\ttydrive.exe" -ResultsDir $results
$rc = $LASTEXITCODE
# App check (Java, postgres, nginx): its output goes to results\app.txt; the workflow requires its APP PASS line.
$app = & "$PSScriptRoot\app-check.ps1" -Podman $podman -EngineCtl $ctl 2>&1 | Tee-Object -FilePath "$results\app.txt"
$app
# A client call starts a stopped engine by itself; it must come up with the share of the last start.
& $Exe stop
$o = & $docker run --rm -v "${cb}:/m" $pre cat /m/x.txt 2>&1 | Out-String; $o
Extra 'autostart-keeps-share' ($LASTEXITCODE -eq 0 -and $o -match 'bind-ok')
# The engine's logs are collected by the workflow (ci/collect-engine-logs.ps1), also when this script is killed.
& $Exe stop
exit $rc
