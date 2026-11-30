# Runs as the standard CI user: starts the engine with the launcher and runs the Podman acceptance of the pinned
# gvisor-windows checkout (test/e2e/podman-acceptance/run.ps1, the 10 steps) against it.
param([Parameter(Mandatory)][string]$Root, [Parameter(Mandatory)][string]$Exe, [Parameter(Mandatory)][string]$Gvisor,
  [string]$FsMode = 'native', [string]$Only = 'all')
$ErrorActionPreference = 'Continue'
# Engine settings of the platform under test (gvisor-windows ADR 0020); the launcher passes its environment on to runsc.exe.
switch ($FsMode) {
  'native' { $env:WINSTUB_FSMODE = 'native' }
  'rewrite' { $env:WINSTUB_FSMODE = 'rewrite'; $env:WINSTUB_KEEP_AVX512 = '1' }
  'rewrite-fxsave' { $env:WINSTUB_FSMODE = 'rewrite'; $env:WINSTUB_FPMODE = 'fxsave' }
  'default' { }
  default { throw "unknown mode $FsMode" }
}
"fsmode=$FsMode WINSTUB_FSMODE=$env:WINSTUB_FSMODE WINSTUB_KEEP_AVX512=$env:WINSTUB_KEEP_AVX512"
$work = "$Root\std"; New-Item -ItemType Directory -Force $work, "$work\share" | Out-Null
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
$status = & $Exe status | Out-String
$status
$line = ($status -split [Environment]::NewLine | Where-Object { $_ -match '^\s*podman:' } | Select-Object -First 1) -replace '^\s*podman:\s*podman ', ''
$pipe = if ($status -match 'DOCKER_HOST=npipe:////\./pipe/(\S+)') { $Matches[1] } else { throw "status prints no pipe" }
$url = ($line.Trim() -split " ")[-1]
$graph = & $podman info --format '{{.Store.GraphDriverName}}: {{.Store.GraphStatus}}'
"graph: $graph"
$nativeDiffFail = "$graph" -notmatch 'Native Overlay Diff:\s*true'
if ($nativeDiffFail) { Write-Host 'native overlay diff is not true' }
# The wrapped client's stdout is the client's alone: `ps --format json` must parse.
$pre = 'mirror.gcr.io/library/alpine:3.20'
& $podman run -d --name jsoncheck $pre sleep 120 | Out-Null
$j = (& $podman ps -a --format json | Out-String)
try { $ps = $j | ConvertFrom-Json; $jsonOk = [bool](@($ps) | Where-Object { "$($_.Names)" -match 'jsoncheck' }) } catch { $jsonOk = $false }
"EXTRA ps-format-json $(if ($jsonOk) { 'PASS' } else { 'FAIL' })" | Tee-Object -FilePath "$work\extra.txt"
& $podman rm -f jsoncheck | Out-Null
$steps = if ($Only -and $Only -ne 'all') { [int[]]($Only -split "[, ]+" | Where-Object { $_ }) } else { 1..10 }
& "$Gvisor\test\e2e\podman-acceptance\run.ps1" -Podman $podman -Docker $docker -PodmanUrl $url -Pipe $pipe -ShareDir "$work\share" `
  -Only $steps -EngineCtl $ctl -TtyDrive "$Root\bin\ttydrive.exe" -ResultsDir "$work\results"
$rc = $LASTEXITCODE
if ($rc -eq 0 -and ($nativeDiffFail -or -not $jsonOk)) { $rc = 1 }
# App check (Java, postgres, nginx): its output goes to results\app.txt; the workflow requires its APP PASS line.
$app = & "$PSScriptRoot\app-check.ps1" -Podman $podman -EngineCtl $ctl 2>&1 | Tee-Object -FilePath "$work\results\app.txt"
$app
# Logs and bundle of the engine, for the artifact (the standard user's profile is not uploaded).
$inst = Join-Path $env:LOCALAPPDATA 'podman-portable\instances\default'
New-Item -ItemType Directory -Force "$work\engine" | Out-Null
Copy-Item "$inst\logs", "$inst\bundle" "$work\engine" -Recurse -ErrorAction SilentlyContinue
& $Exe stop
exit $rc
