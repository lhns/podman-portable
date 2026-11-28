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
$podman = (Get-ChildItem "$Root\tools" -Recurse -Filter podman.exe | Select-Object -First 1).FullName
$docker = (Get-ChildItem "$Root\tools" -Recurse -Filter docker.exe | Select-Object -First 1).FullName
$env:DOCKER_CONFIG = "$Root\tools\dockercfg"
& $podman --version; & $docker --version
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
$url = ($line.Trim() -split " ")[-1]
Invoke-Expression "& '$podman' $line"
& $podman system connection list
$graph = & $podman info --format '{{.Store.GraphDriverName}}: {{.Store.GraphStatus}}'
"graph: $graph"
$nativeDiffFail = "$graph" -notmatch 'Native Overlay Diff:\s*true'
if ($nativeDiffFail) { Write-Host 'native overlay diff is not true' }
$steps = if ($Only -and $Only -ne 'all') { [int[]]($Only -split "[, ]+" | Where-Object { $_ }) } else { 1..10 }
& "$Gvisor\test\e2e\podman-acceptance\run.ps1" -Podman $podman -Docker $docker -PodmanUrl $url -Pipe podman-default -ShareDir "$work\share" `
  -Only $steps -EngineCtl $ctl -TtyDrive "$Root\bin\ttydrive.exe" -ResultsDir "$work\results"
$rc = $LASTEXITCODE
if ($rc -eq 0 -and $nativeDiffFail) { $rc = 1 }
# Logs and bundle of the engine, for the artifact (the standard user's profile is not uploaded).
$inst = Join-Path $env:LOCALAPPDATA 'podman-portable\instances\default'
New-Item -ItemType Directory -Force "$work\engine" | Out-Null
Copy-Item "$inst\logs", "$inst\bundle" "$work\engine" -Recurse -ErrorAction SilentlyContinue
& $Exe stop
exit $rc
