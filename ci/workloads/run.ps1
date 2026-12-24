# Runs as the standard CI user: sets the engine mode, installs the launcher's clients, starts the engine with -Share, runs
# ci/workloads/<Workload>/run.ps1 (dot-sourced, so it sees the helpers and variables below) and stops the engine.
# On Linux (pwsh) the same: mode linux is podman-portable's Linux engine, mode stock the runner's own Docker (the control).
# Results: one line per check in <Out>\results.txt, "WL <workload> <check> PASS|FAIL|INFRA|SKIP <detail>", and a final
# "WL <workload> done" when the workload script returned. INFRA is a failure outside the engine (a registry refused a pull).
param([Parameter(Mandatory)][string]$Workload, [Parameter(Mandatory)][string]$Mode, [Parameter(Mandatory)][string]$Exe,
  [Parameter(Mandatory)][string]$Out, [Parameter(Mandatory)][string]$Share, [string]$Tools = '', [string]$Work = '', [int]$SoakMinutes = 90,
  [string]$ShareHandles = '', [string]$SoakLimits = 'false', [string]$RunscExtra = '')
# Share: the --share folder (writable; guest path $ShareGuest). Tools: read-only things prepare.ps1 put there as the admin.
# Work: writable scratch outside the uploaded results. Out: results.txt and anything worth uploading (keep it small).
$ErrorActionPreference = 'Continue'
# RunscExtra: RUNSC_EXTRA_FLAGS of the engine (e.g. --debug --debug-log=<dir>/ --strace), for a diagnosis rerun.
if ($RunscExtra) { $env:RUNSC_EXTRA_FLAGS = $RunscExtra }
# ShareHandles: --share-handles of every start (gvisor-windows ADR 0036); '' or none leaves the default (none: an exe without the flag).
$shareHandles = @(if ($ShareHandles -and $ShareHandles -ne 'none') { '--share-handles', $ShareHandles })
$results = Join-Path $Out results.txt
# The engine settings of each mode, as in ci/acceptance.ps1; the launcher passes its environment on to runsc.exe.
# common.ps1 is Windows only: the Linux jobs get the workloads folder copied alone, and their modes set nothing.
if ($IsWindows) { . "$PSScriptRoot\..\common.ps1"; Set-StubMode $Mode -Also 'linux', 'stock' }
elseif ($Mode -notin 'linux', 'stock') { throw "unknown mode $Mode on Linux" }
"WL mode=$Mode WINSTUB_FSMODE=$env:WINSTUB_FSMODE WINSTUB_FPMODE=$env:WINSTUB_FPMODE"

# --- helpers for the workload scripts
# Check <name> <ok> [detail]: records PASS or FAIL. Infra <name> <detail>: a failure that is not the engine's.
function Check([string]$name, [bool]$ok, [string]$detail = '') {
  $l = "WL $Workload $name $(if ($ok) { 'PASS' } else { 'FAIL' }) $($detail -replace '[\r\n]+', ' / ')"
  $l | Tee-Object -FilePath $results -Append
}
function Infra([string]$name, [string]$detail) { "WL $Workload $name INFRA $($detail -replace '[\r\n]+', ' / ')" | Tee-Object -FilePath $results -Append }
function Skip([string]$name, [string]$detail) { "WL $Workload $name SKIP $($detail -replace '[\r\n]+', ' / ')" | Tee-Object -FilePath $results -Append }
# Result <name> <ok> [detail]: a gating Check when the workload script lists the name in $Gated, otherwise an info line that
# does not gate (SKIP "not gated, would be PASS|FAIL: ..."). A check is promoted by adding its name to the workload's $Gated.
$Gated = @()
function Result([string]$name, [bool]$ok, [string]$detail = '') {
  if ($Gated -contains $name) { Check $name $ok $detail } else { Skip $name "not gated, would be $(if ($ok) { 'PASS' } else { 'FAIL' }): $detail" }
}
function Log([string]$m) {
  $l = "WL $(Get-Date -Format 'HH:mm:ss') $m"
  Write-Host $l
  # (a copy in the out folder: cleanstorm's pusher sends its tail away while the job runs)
  try { Add-Content -Path (Join-Path $Out 'workload.log') -Value $l } catch {}
}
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

# Invoke-Timed <seconds> <args> [exe]: runs $podman (or exe) with a hard timeout, so a hang ends as Rc 124 instead of at the
# job's limit. Returns Rc, Secs, Out. A timed-out client is killed, not its container: name the container and rm -f it after.
function Invoke-Timed([int]$sec, [string[]]$a, [string]$exe = $podman) {
  $t = Get-Date
  $j = Start-Job { param($e, $a) $o = & $e @a 2>&1 | Out-String; [pscustomobject]@{ Out = $o; Rc = $LASTEXITCODE } } -ArgumentList $exe, $a
  if (Wait-Job $j -Timeout $sec) { $r = Receive-Job $j; $rc = [int]$r.Rc; $o = "$($r.Out)" } else { Stop-Job $j; $rc = 124; $o = "TIMEOUT after $sec s" }
  Remove-Job $j -Force
  [pscustomobject]@{ Rc = $rc; Secs = [math]::Round(((Get-Date) - $t).TotalSeconds, 1); Out = $o.Trim() }
}
# Run-ShTimed <seconds> <image> <script file> [podman run args]: Run-Sh with a hard timeout (Invoke-Timed's result). Give the
# container a --name in the run args when it must be removed after a timeout.
function Run-ShTimed([int]$sec, [string]$image, [string]$file, [string[]]$runArgs = @()) {
  $b64 = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes(((Get-Content -Raw $file) -replace "`r", '')))
  Invoke-Timed $sec (@('run', '--rm') + $runArgs + @($image, 'sh', '-c', "echo $b64 | base64 -d >/tmp/wl.sh && sh /tmp/wl.sh"))
}
# Start-Sh <name> <image> <script file> [podman run args]: like Run-Sh, but detached (-d --name <name>) for a server; the script
# typically writes its config and execs the server. Returns podman run's output; $LASTEXITCODE is podman run's.
function Start-Sh([string]$name, [string]$image, [string]$file, [string[]]$runArgs = @()) {
  $b64 = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes(((Get-Content -Raw $file) -replace "`r", '')))
  & $podman rm -f $name *> $null
  & $podman run -d --name $name @runArgs $image sh -c "echo $b64 | base64 -d >/tmp/wl.sh && exec sh /tmp/wl.sh" 2>&1 | Out-String
}
# Get-Http <url> [seconds] [pattern]: GET from the host (a published port on 127.0.0.1), retried every 2 s until the status is
# 200 and the body matches pattern. Returns Ok, Code, Secs, Body (the last attempt's; an error's message when there was none).
function Get-Http([string]$url, [int]$sec = 60, [string]$pattern = '') {
  $t = Get-Date; $box = @{ code = 0; body = '' }
  $ok = Wait-Until $sec {
    try { $r = Invoke-WebRequest -UseBasicParsing -TimeoutSec 10 -SkipHttpErrorCheck $url; $box.code = [int]$r.StatusCode; $box.body = "$($r.Content)" }
    catch { $box.code = 0; $box.body = "$_" }
    $box.code -eq 200 -and (-not $pattern -or $box.body -match $pattern)
  }
  [pscustomobject]@{ Ok = $ok; Code = $box.code; Secs = [math]::Round(((Get-Date) - $t).TotalSeconds, 1); Body = $box.body.Trim() }
}
# Ctr-State <name>: "status exit=N oom=bool" of a container (exit 132 SIGILL, 134 abort, 139 SIGSEGV, 137 kill), and its last
# 300 log lines saved to $Out/ctr-<name>.log. Call it before removing a container whose check failed or that ran a server.
function Ctr-State([string]$name) {
  & $podman logs --tail 300 $name 2>&1 | Set-Content "$Out/ctr-$name.log"
  (& $podman inspect --format '{{.State.Status}} exit={{.State.ExitCode}} oom={{.State.OOMKilled}}' $name 2>&1 | Out-String).Trim()
}
# Remove-Images <images>: frees the runner's disk after a workload part (the runner's disk is small).
function Remove-Images([string[]]$images) { foreach ($i in $images) { & $podman rmi -f $i *> $null } }

# --- variables for the workload scripts
$WorkloadDir = Join-Path $PSScriptRoot $Workload
# As the launcher maps it: a Windows folder under /mnt/<drive>, a Linux folder at its own path.
$ShareGuest = if ($IsLinux) { $Share } else { '/mnt/' + $Share.Substring(0, 1).ToLower() + ($Share.Substring(2) -replace '\\', '/') }

$Pipe = ''
# The sweep compares against stock Podman, the others against the runner's Docker.
if ($Mode -eq 'stock' -and $Workload -eq 'sweep') { $podman = 'podman'; $docker = 'podman'; & $podman version }
elseif ($Mode -eq 'stock') { $podman = 'docker'; $docker = 'docker'; & $docker version --format 'stock docker {{.Server.Version}}' }
else {
  & $Exe install
  if ($LASTEXITCODE -ne 0) { Check 'launcher-install' $false "exit $LASTEXITCODE"; exit 1 }
  if ($IsLinux) { $podman = "$HOME/.local/bin/podman"; $docker = "$HOME/.local/bin/docker" }
  else { $podman = "$env:LOCALAPPDATA\podman-portable\bin\podman.exe"; $docker = "$env:LOCALAPPDATA\podman-portable\bin\docker.exe" }
  $t = Get-Date
  # The sweep and cleanstorm can take a goroutine dump of a hung engine (runsc memdump -stacks needs this at start; node engine-win-api-hang-after-cp).
  if ($IsWindows -and ($Workload -eq 'sweep' -or $Workload -eq 'cleanstorm')) { $env:RUNSC_MEM_DUMP = '1' }
  # cleanstorm: the Go scheduler's state every 10 s in the engine log (node platform-commit-edge-stuck-engine: idle Ps or
  # full run queues while the engine is stuck).
  if ($IsWindows -and $Workload -eq 'cleanstorm') { $env:GODEBUG = 'schedtrace=10000' }
  & $Exe start --share $Share @shareHandles
  $rc = $LASTEXITCODE
  Log "start took $([int]((Get-Date) - $t).TotalSeconds) s (exit $rc)"
  if ($rc -ne 0) { Check 'engine-start' $false "exit $rc"; exit 1 }
  $status = & $Exe status | Out-String
  $status
  $Pipe = if ($status -match 'DOCKER_HOST=npipe:////\./pipe/(\S+)') { $Matches[1] } else { '' }
}
try {
  . (Join-Path $WorkloadDir 'run.ps1')
  "WL $Workload done" | Tee-Object -FilePath $results -Append
} catch {
  Check 'script-error' $false "$_ at $($_.InvocationInfo.PositionMessage)"
} finally {
  # Whatever the workload did, the engine must still answer at the end.
  & $podman info *> $null
  Check 'engine-alive-at-end' ($LASTEXITCODE -eq 0) "podman info exit $LASTEXITCODE"
  if ($Mode -ne 'stock') { & $Exe stop }
}
exit 0
