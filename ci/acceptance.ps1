# Runs as the standard CI user: starts the engine with the launcher and runs the Podman acceptance of the pinned
# gvisor-windows checkout (test/e2e/podman-acceptance/run.ps1, the 10 steps) against it.
param([Parameter(Mandatory)][string]$Root, [Parameter(Mandatory)][string]$Exe, [Parameter(Mandatory)][string]$Gvisor,
  [string]$FsMode = 'native', [string]$Only = 'all', [switch]$ForceExecTimeout)
$ErrorActionPreference = 'Continue'
. "$PSScriptRoot\common.ps1"
# Engine settings of the platform under test (gvisor-windows ADR 0020); the launcher passes its environment on to runsc.exe.
Set-StubMode $FsMode -Also 'default'
"fsmode=$FsMode WINSTUB_FSMODE=$env:WINSTUB_FSMODE"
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
# A command of the harness that hits its timeout makes the snapshot of ci/exec-timeout-snapshot.ps1 (node
# ops-acceptance-exec-timeout-snapshot; harness versions without the hook ignore this). The Sentry's stacks need
# RUNSC_MEM_DUMP at engine start. -ForceExecTimeout (test only, off by default) makes step 10 run an exec that never ends.
$env:RUNSC_MEM_DUMP = '1'
$env:ACC_TIMEOUT_SNAPSHOT = "$PSScriptRoot\exec-timeout-snapshot.ps1"
if ($ForceExecTimeout) { $env:ACC_FORCE_EXEC_TIMEOUT = '1' }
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
# A bind of a folder outside the share fails in the engine (it sees only the share); the launcher says why, after a podman or
# docker run and a compose call. A missing folder inside the share fails without that hint.
$ob = "$work\outside"; New-Item -ItemType Directory -Force $ob | Out-Null
$hint = [regex]::Escape("$ob cannot be bound: it is outside the shared folder")
$o1 = & $docker run --rm -v "${ob}:/m" $pre true 2>&1 | Out-String; $r1 = $LASTEXITCODE; "docker run outside (exit $r1): $o1"
$o2 = & $podman run --rm -v "${ob}:/m" $pre true 2>&1 | Out-String; $r2 = $LASTEXITCODE; "podman run outside (exit $r2): $o2"
"services:`n  c:`n    image: $pre`n    command: [echo, x]`n    volumes:`n      - {type: bind, source: '$ob', target: /m}`n" | Set-Content "$work\composeout.yaml" -Encoding ascii
$o3 = & $docker compose -p accout -f "$work\composeout.yaml" run --rm -T c 2>&1 | Out-String; $r3 = $LASTEXITCODE; "compose long syntax outside (exit $r3): $o3"
$o4 = & $docker run --rm -v "$work\share\nosuchdir:/m" $pre true 2>&1 | Out-String; $r4 = $LASTEXITCODE; "docker run missing inside the share (exit $r4): $o4"
# The short syntax (Docker's Binds, which would create a missing source) fails the same way, so nothing lands in the engine's root.
"services:`n  c:`n    image: $pre`n    command: [echo, x]`n    volumes:`n      - '${ob}:/m'`n" | Set-Content "$work\composeout2.yaml" -Encoding ascii
$o5 = & $docker compose -p accout2 -f "$work\composeout2.yaml" run --rm -T c 2>&1 | Out-String; $r5 = $LASTEXITCODE; "compose short syntax outside (exit $r5): $o5"
Extra 'bind-outside-share' ($r1 -ne 0 -and $o1 -match $hint -and $r2 -ne 0 -and $o2 -match $hint -and $r3 -ne 0 -and $o3 -match $hint -and $r5 -ne 0 -and $o5 -match $hint -and $r4 -ne 0 -and $o4 -notmatch 'cannot be bound')
& $docker compose -p accout -f "$work\composeout.yaml" down 2>&1 | Out-Null; & $docker compose -p accout2 -f "$work\composeout2.yaml" down 2>&1 | Out-Null
# A container that mounts the Docker socket reaches the engine's API (Testcontainers' Ryuk, docker-in-docker clients; ADR 0012).
$curl = 'mirror.gcr.io/curlimages/curl:8.10.1'
& $podman pull $curl | Out-Null
$o = & $docker run --rm --user 0 -v /var/run/docker.sock:/var/run/docker.sock --entrypoint sh $curl -c 'curl -sS --unix-socket /var/run/docker.sock http://d/_ping; echo; curl -sS --unix-socket /var/run/docker.sock "http://d/containers/json?all=true"' 2>&1 | Out-String; $o
Extra 'docker-socket-mount' ($LASTEXITCODE -eq 0 -and $o -match '(?m)^OK\s*$' -and $o -match '\[')
# The engine's API has no authentication: a container that does not mount the socket must not reach it over TCP 8888, on the
# default network, a user-defined one or the host's (the engine's). Every address must give a probe line (no vacuous pass), none may answer OK.
$apiSh = 'gw=$(ip route | awk "/default/{print \$3}"); for h in ${gw:-no-gateway} 10.88.0.1 10.0.2.15 10.0.2.2 host.containers.internal; do b=$(curl -s -m 5 http://$h:8888/_ping); echo "probe $h: [$b] rc=$?"; done'
$o = & $docker run --rm --user 0 --entrypoint sh $curl -c $apiSh 2>&1 | Out-String; $o
& $podman network create accapi | Out-Null
$o2 = & $docker run --rm --user 0 --network accapi --entrypoint sh $curl -c $apiSh 2>&1 | Out-String; $o2
& $podman network rm accapi | Out-Null
$probes = { param($t) @([regex]::Matches($t, '(?m)^probe (\S+): \[(.*?)\] rc=(\d+)')) }
# A --network host container shares the engine's network namespace: only a unix-socket-only API (ADR 0013) keeps it out too.
$o3 = & $docker run --rm --user 0 --network host --entrypoint sh $curl -c 'for h in 127.0.0.1 10.0.2.15; do b=$(curl -s -m 5 http://$h:8888/_ping); echo "probe hostnet $h: [$b] rc=$?"; done' 2>&1 | Out-String; $o3
$ok = (& $probes $o).Count -eq 5 -and (& $probes $o2).Count -eq 5 -and @([regex]::Matches($o3, '(?m)^probe hostnet \S+: \[(.*?)\] rc=\d+')).Count -eq 2 -and
  "$o$o2$o3" -notmatch 'probe (hostnet )?\S+: \[OK\]' -and "$o$o2" -notmatch 'probe no-gateway'
Extra 'api-not-reachable-from-container' $ok
$steps = if ($Only -and $Only -ne 'all') { [int[]]($Only -split "[, ]+" | Where-Object { $_ }) } else { 1..10 }
& "$Gvisor\test\e2e\podman-acceptance\run.ps1" -Podman $podman -Docker $docker -PodmanUrl $url -Pipe $pipe -ShareDir "$work\share" `
  -Only $steps -EngineCtl $ctl -TtyDrive "$Root\bin\ttydrive.exe" -ResultsDir $results
$rc = $LASTEXITCODE
# App check (Java, postgres, nginx): its output goes to results\app.txt; the workflow requires its APP PASS line.
$app = & "$PSScriptRoot\app-check.ps1" -Podman $podman -EngineCtl $ctl 2>&1 | Tee-Object -FilePath "$results\app.txt"
$app
# What the healthcheck loop had to repair (ADR 0017): reconcile catches and the events reader's errors.
Get-ChildItem "$env:LOCALAPPDATA\podman-portable\instances\default\logs\*.err" -ErrorAction SilentlyContinue |
  Select-String -Pattern 'healthcheck-loop .*(reconcile|events:|scheduler .* is gone)' | Select-Object -Last 60 | ForEach-Object { "$($_.Line)".Substring(0, [Math]::Min(250, "$($_.Line)".Length)) }
# A client call starts a stopped engine by itself; it must come up with the share of the last start.
& $Exe stop
# The patched code kept on disk (gvisor-windows ADR 0067, on by default): after the stop, the folder holds entries and only
# this user and SYSTEM have access to it; no engine log says the cache is off.
$pc = "$env:LOCALAPPDATA\podman-portable\patchcache"
$pcBytes = (Get-ChildItem $pc -Recurse -File -ErrorAction SilentlyContinue | Measure-Object -Sum Length).Sum
$acl = Get-Acl $pc -ErrorAction SilentlyContinue
$me = [Security.Principal.WindowsIdentity]::GetCurrent().User.Value
$sids = @($acl.Access | ForEach-Object { $_.IdentityReference.Translate([Security.Principal.SecurityIdentifier]).Value } | Sort-Object -Unique)
$off = @(Get-ChildItem "$env:LOCALAPPDATA\podman-portable\instances\default\logs\*.err" -ErrorAction SilentlyContinue | Select-String -Pattern 'text cache on disk .* is off')
"patchcache: $([int]($pcBytes / 1MB)) MB, protected $($acl.AreAccessRulesProtected), sids $($sids -join ' '), off lines $($off.Count)"
$off | Select-Object -First 3 | ForEach-Object { "$($_.Line)" }
Extra 'text-cache-on-disk' ($pcBytes -gt 0 -and $acl.AreAccessRulesProtected -and $sids.Count -ge 1 -and
  @($sids | Where-Object { $_ -ne $me -and $_ -ne 'S-1-5-18' }).Count -eq 0 -and $off.Count -eq 0)
$t0 = Get-Date
$o = & $docker run --rm -v "${cb}:/m" $pre cat /m/x.txt 2>&1 | Out-String; $o
"autostart run after the stop (disk text cache warm) took $([int]((Get-Date) - $t0).TotalMilliseconds) ms"
Extra 'autostart-keeps-share' ($LASTEXITCODE -eq 0 -and $o -match 'bind-ok')
# The engine's logs are collected by the workflow (ci/collect-engine-logs.ps1), also when this script is killed.
& $Exe stop
exit $rc
