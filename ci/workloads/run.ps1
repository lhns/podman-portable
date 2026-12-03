# Runs as the standard CI user: sets the engine mode, installs the launcher's clients, starts the engine with -Share, runs
# ci/workloads/<Workload>/run.ps1 (dot-sourced, so it sees the helpers and variables below) and stops the engine.
# Results: one line per check in <Out>\results.txt, "WL <workload> <check> PASS|FAIL|INFRA|SKIP <detail>", and a final
# "WL <workload> done" when the workload script returned. INFRA is a failure outside the engine (a registry refused a pull).
param([Parameter(Mandatory)][string]$Workload, [Parameter(Mandatory)][string]$Mode, [Parameter(Mandatory)][string]$Exe,
  [Parameter(Mandatory)][string]$Out, [Parameter(Mandatory)][string]$Share, [string]$Tools = '', [string]$Work = '', [int]$SoakMinutes = 90,
  [string]$ShareHandles = '', [string]$SoakLimits = 'false')
# Share: the --share folder (writable; guest path $ShareGuest). Tools: read-only things prepare.ps1 put there as the admin.
# Work: writable scratch outside the uploaded results. Out: results.txt and anything worth uploading (keep it small).
$ErrorActionPreference = 'Continue'
# ShareHandles: --share-handles of every start (gvisor-windows ADR 0036); '' or none leaves the default (none: an exe without the flag).
$shareHandles = @(if ($ShareHandles -and $ShareHandles -ne 'none') { '--share-handles', $ShareHandles })
$results = "$Out\results.txt"
# The engine settings of each mode, as in ci/acceptance.ps1; the launcher passes its environment on to runsc.exe.
switch ($Mode) {
  'native' { $env:WINSTUB_FSMODE = 'native' }
  'rewrite' { $env:WINSTUB_FSMODE = 'rewrite'; $env:WINSTUB_KEEP_AVX512 = '1' }
  'rewrite-fxsave' { $env:WINSTUB_FSMODE = 'rewrite'; $env:WINSTUB_FPMODE = 'fxsave' }
  default { throw "unknown mode $Mode" }
}
"WL mode=$Mode WINSTUB_FSMODE=$env:WINSTUB_FSMODE WINSTUB_KEEP_AVX512=$env:WINSTUB_KEEP_AVX512 WINSTUB_FPMODE=$env:WINSTUB_FPMODE"

# --- helpers for the workload scripts
# Check <name> <ok> [detail]: records PASS or FAIL. Infra <name> <detail>: a failure that is not the engine's.
function Check([string]$name, [bool]$ok, [string]$detail = '') {
  $l = "WL $Workload $name $(if ($ok) { 'PASS' } else { 'FAIL' }) $($detail -replace '[\r\n]+', ' / ')"
  $l | Tee-Object -FilePath $results -Append
}
function Infra([string]$name, [string]$detail) { "WL $Workload $name INFRA $($detail -replace '[\r\n]+', ' / ')" | Tee-Object -FilePath $results -Append }
function Skip([string]$name, [string]$detail) { "WL $Workload $name SKIP $($detail -replace '[\r\n]+', ' / ')" | Tee-Object -FilePath $results -Append }
function Log([string]$m) { Write-Host "WL $(Get-Date -Format 'HH:mm:ss') $m" }
# Pull <image>: docker.io with retries and a pause between them (rate limits); a pull is never killed, since an abandoned unpack
# keeps running in the engine. Returns $true when the image is there; records INFRA pull-<image> otherwise.
function Pull([string]$image) {
  for ($i = 1; $i -le 4; $i++) {
    $t = Get-Date
    $o = & $podman pull -q $image 2>&1 | Out-String
    if ($LASTEXITCODE -eq 0) { Log "pulled $image in $([int]((Get-Date) - $t).TotalSeconds) s"; return $true }
    Log "pull $image attempt $i failed: $($o.Trim())"
    if ($o -notmatch 'toomanyrequests|429|timeout|TLS handshake|connection reset|EOF|i/o timeout|503|502') { break }
    Start-Sleep (60 * $i)
  }
  Infra "pull-$($image -replace '[^A-Za-z0-9._-]', '_')" $o.Trim()
  $false
}
# The engine restarted with the same share (what a user does with stop and start); waits until it answers.
function Restart-Engine {
  # The launcher's output goes to the host, so the result is only $up.
  & $Exe stop | Out-Host
  & $Exe start --share $Share @shareHandles | Out-Host
  $d = (Get-Date).AddSeconds(120)
  do { & $podman info *> $null; $up = ($LASTEXITCODE -eq 0); if (-not $up) { Start-Sleep 2 } } while (-not $up -and (Get-Date) -lt $d)
  $up
}
# Wait-Until <seconds> <scriptblock>: polls every 2 s until the block returns true.
function Wait-Until([int]$sec, [scriptblock]$cond) {
  $d = (Get-Date).AddSeconds($sec)
  while ((Get-Date) -lt $d) { if (& $cond) { return $true }; Start-Sleep 2 }
  $false
}
# Runs an sh script from the workload's folder in a container: Run-Sh <image> <script file> [podman run args...].
# The script goes in base64 (CRLF stripped), so no bind mount is needed; returns the output, $LASTEXITCODE is the container's.
function Run-Sh([string]$image, [string]$file, [string[]]$runArgs = @()) {
  $b64 = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes(((Get-Content -Raw $file) -replace "`r", '')))
  & $podman run --rm @runArgs $image sh -c "echo $b64 | base64 -d >/tmp/wl.sh && sh /tmp/wl.sh" 2>&1 | Out-String
}

# --- variables for the workload scripts
$WorkloadDir = "$PSScriptRoot\$Workload"
$ShareGuest = '/mnt/' + $Share.Substring(0, 1).ToLower() + ($Share.Substring(2) -replace '\\', '/')  # as the launcher maps it

& $Exe install
if ($LASTEXITCODE -ne 0) { Check 'launcher-install' $false "exit $LASTEXITCODE"; exit 1 }
$podman = "$env:LOCALAPPDATA\podman-portable\bin\podman.exe"; $docker = "$env:LOCALAPPDATA\podman-portable\bin\docker.exe"
$t = Get-Date
& $Exe start --share $Share @shareHandles
$rc = $LASTEXITCODE
Log "start took $([int]((Get-Date) - $t).TotalSeconds) s (exit $rc)"
if ($rc -ne 0) { Check 'engine-start' $false "exit $rc"; exit 1 }
$status = & $Exe status | Out-String
$status
$Pipe = if ($status -match 'DOCKER_HOST=npipe:////\./pipe/(\S+)') { $Matches[1] } else { '' }
try {
  . "$WorkloadDir\run.ps1"
  "WL $Workload done" | Tee-Object -FilePath $results -Append
} catch {
  Check 'script-error' $false "$_ at $($_.InvocationInfo.PositionMessage)"
} finally {
  # Whatever the workload did, the engine must still answer at the end.
  & $podman info *> $null
  Check 'engine-alive-at-end' ($LASTEXITCODE -eq 0) "podman info exit $LASTEXITCODE"
  & $Exe stop
}
exit 0
