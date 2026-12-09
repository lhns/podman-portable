<#
.SYNOPSIS
  ADR 0018 (Podman's state DB in WAL mode), run as a fresh standard user (run-as-standard-user.ps1):
  1. Disk flushes per `podman run`, for this build (-Exe, patched Podman) and a release (-Old, unpatched). Each exe gets two
     engine sessions on their own data folders: A = start, pull, one warm-up run, stop; B = the same plus -Runs more runs.
     The engine (GVISOR_PROFSTATS=1) prints its host-call counters into its log at exit; flushes per run = (B - A) / Runs.
  2. Crash test with -Exe: containers are created in a loop, the engine is killed hard in the middle, and after the next start
     every container whose command had succeeded must be listed and a `run` must work.
  Results: <Out>\wal-flush.md (also for the step summary), <Out>\profstats-*.txt.
.PARAMETER Exe  this build's podman-portable.exe
.PARAMETER Old  the exe of a release without the patch
.PARAMETER Work writable scratch folder (data folders of the sessions)
.PARAMETER Out  writable folder for the results
#>
param([Parameter(Mandatory)][string]$Exe, [Parameter(Mandatory)][string]$Old, [Parameter(Mandatory)][string]$Work,
  [Parameter(Mandatory)][string]$Out, [int]$Runs = 10, [int]$KillAfter = 20)
$ErrorActionPreference = 'Continue'
$img = 'mirror.gcr.io/library/alpine:3.20'
$script:Tag = 'wal'
. "$PSScriptRoot\common.ps1"
$md = [Collections.Generic.List[string]]::new()
$realLocal = $env:LOCALAPPDATA

# Points the launcher at its own data folder (it reads LOCALAPPDATA; the environment is passed on to runsc.exe).
function Use-Data([string]$name) {
  $d = Join-Path $Work $name
  if (Test-Path $d) { Remove-Item $d -Recurse -Force -ErrorAction Continue }
  New-Item -ItemType Directory -Force $d | Out-Null
  $env:LOCALAPPDATA = $d
  $d
}
function Podman { & "$env:LOCALAPPDATA\podman-portable\bin\podman.exe" @args }
function Instance { "$env:LOCALAPPDATA\podman-portable\instances\default" }
function Start-Engine([string]$exe) {
  $o = Pp $exe @('install'); if ($LASTEXITCODE -ne 0) { Fail "install ($exe)"; return $false }
  $o = Pp $exe @('start'); if ($LASTEXITCODE -ne 0) { Fail "start ($exe)"; return $false }
  $true
}
function Pull-Image {
  for ($i = 1; $i -le 3; $i++) { Podman pull -q $img | Out-Null; if ($LASTEXITCODE -eq 0) { return $true }; Start-Sleep (10 * $i) }
  Fail "pull $img"; $false
}
# The state DB files below the instance (what journal mode the store is in).
function Db-Files {
  @(Get-ChildItem (Instance) -Recurse -Force -File -Filter 'db.sql*' -ErrorAction SilentlyContinue | ForEach-Object { "$($_.Name) ($($_.Length) bytes)" }) -join ', '
}
# The counters of the newest engine log: @{ Nt = count; NtMs; Ffb = count; FfbMs; Lines = all PROFSTATS lines }.
function Get-Prof {
  $err = Get-ChildItem "$(Instance)\logs" -Filter 'engine-*.err' | Sort-Object LastWriteTime | Select-Object -Last 1
  $lines = @(Get-Content $err.FullName | Where-Object { $_ -match '^PROFSTATS' })
  $r = @{ Lines = $lines; Nt = 0; NtMs = 0.0; Ffb = 0; FfbMs = 0.0 }
  foreach ($l in $lines) {
    if ($l -match 'winhost\s+NtFlushBuffersFileEx\b[^)]*\)\s+(\d+)\s+([\d.]+)') { $r.Nt += [int]$Matches[1]; $r.NtMs += [double]$Matches[2] }
    elseif ($l -match 'winhost\s+FlushFileBuffers\b[^)]*\)\s+(\d+)\s+([\d.]+)') { $r.Ffb += [int]$Matches[1]; $r.FfbMs += [double]$Matches[2] }
  }
  $r
}
# One session: start, pull, warm-up run, $extra more runs, stop. Returns the counters (and ms per run).
function Session([string]$exe, [string]$name, [int]$extra) {
  Step "session $name ($extra extra runs)"
  $null = Use-Data $name
  $env:GVISOR_PROFSTATS = '1'
  $up = Start-Engine $exe
  Remove-Item Env:GVISOR_PROFSTATS
  if (-not $up) { return $null }
  [void](Pull-Image)
  Podman run --rm $img true | Out-Null; if ($LASTEXITCODE -ne 0) { Fail "$name warm-up run" }
  $sw = [Diagnostics.Stopwatch]::StartNew()
  for ($i = 0; $i -lt $extra; $i++) { Podman run --rm $img true | Out-Null; if ($LASTEXITCODE -ne 0) { Fail "$name run $i" } }
  $ms = if ($extra) { [int]($sw.ElapsedMilliseconds / $extra) } else { 0 }
  $files = Db-Files
  Write-Host "wal: [$name] DB files while the engine runs: $files"
  $null = Pp $exe @('stop')
  $filesStopped = Db-Files
  Write-Host "wal: [$name] DB files after stop: $filesStopped"
  $p = Get-Prof
  $p.Lines | Set-Content "$Out\profstats-$name.txt"
  Copy-Item "$(Instance)\logs" "$Out\logs-$name" -Recurse -Force -ErrorAction Continue
  if ($p.Lines.Count -eq 0) { Write-Host "wal: [$name] WARN no PROFSTATS lines in the engine log (exe without the counters?)" }
  $p.MsPerRun = $ms; $p.Files = $files; $p.FilesStopped = $filesStopped
  Write-Host "wal: [$name] NtFlushBuffersFileEx $($p.Nt) ($($p.NtMs) ms), FlushFileBuffers $($p.Ffb) ($($p.FfbMs) ms), $ms ms per run"
  $p
}
function Measure-Exe([string]$exe, [string]$label) {
  $a = Session $exe "$label-A" 0
  $b = Session $exe "$label-B" $Runs
  if (-not $a -or -not $b) { Fail "$label sessions"; return $null }
  $r = [pscustomobject]@{
    Label = $label; Nt = ($b.Nt - $a.Nt) / $Runs; Ffb = ($b.Ffb - $a.Ffb) / $Runs
    NtMs = ($b.NtMs - $a.NtMs) / $Runs; FfbMs = ($b.FfbMs - $a.FfbMs) / $Runs; MsPerRun = $b.MsPerRun
    A = "$($a.Nt)/$($a.Ffb)"; B = "$($b.Nt)/$($b.Ffb)"; Files = $b.Files; FilesStopped = $b.FilesStopped; Counted = ($a.Lines.Count -gt 0 -and $b.Lines.Count -gt 0)
  }
  Write-Host ("wal: [$label] flushes per run: NtFlushBuffersFileEx {0:N1} ({1:N1} ms), FlushFileBuffers {2:N1} ({3:N1} ms); {4} ms per run" -f $r.Nt, $r.NtMs, $r.Ffb, $r.FfbMs, $r.MsPerRun)
  $r
}

try {
  New-Item -ItemType Directory -Force $Out | Out-Null
  Step 'flushes per run: this build (patched Podman), then the release (unpatched)'
  $after = Measure-Exe $Exe 'after'
  $before = Measure-Exe $Old 'before'
  $md.Add('### Disk flushes per `podman run`')
  $md.Add('')
  $md.Add("(B - A) / $Runs from two sessions per exe (A: start, pull, 1 run; B: A plus $Runs runs). Counters from GVISOR_PROFSTATS.")
  $md.Add('')
  $md.Add('| exe | NtFlushBuffersFileEx / run | ms / run | FlushFileBuffers / run | ms / run | A (nt/ffb) | B (nt/ffb) | wall ms / run |')
  $md.Add('|---|---|---|---|---|---|---|---|')
  foreach ($r in @($after, $before)) {
    if ($r) { $md.Add(('| {0} | {1:N1} | {2:N1} | {3:N1} | {4:N1} | {5} | {6} | {7} |' -f $r.Label, $r.Nt, $r.NtMs, $r.Ffb, $r.FfbMs, $r.A, $r.B, $r.MsPerRun)) }
  }
  $md.Add('')
  if ($after) { $md.Add("DB files, after, engine running: $($after.Files)"); $md.Add(''); $md.Add("DB files, after, engine stopped: $($after.FilesStopped)"); $md.Add('') }
  if ($before) { $md.Add("DB files, before, engine running: $($before.Files)"); $md.Add('') }
  foreach ($r in @($after, $before)) {
    if ($r -and -not $r.Counted) { Fail "$($r.Label): no PROFSTATS counters, the flush numbers are void" }
  }
  if ($after -and $before -and $before.Counted -and $after.Counted -and ($after.Nt + $after.Ffb) -ge ($before.Nt + $before.Ffb)) {
    Fail 'the patched build does not flush less per run than the release'
  }

  Step 'crash test: kill the engine in the middle of a create loop'
  $null = Use-Data 'crash'
  if (-not (Start-Engine $Exe)) { throw 'engine did not start' }
  [void](Pull-Image)
  $enginePid = (Get-Content -Raw "$(Instance)\engine.json" | ConvertFrom-Json).PID
  Write-Host "wal: engine pid $enginePid, kill after $KillAfter s"
  $killer = Start-ThreadJob -ArgumentList $enginePid, $KillAfter -ScriptBlock {
    param($p, $s)
    Start-Sleep $s
    $o = & taskkill /PID $p /T /F 2>&1 | Out-String
    "$(Get-Date -Format 'HH:mm:ss.fff') taskkill exit $LASTEXITCODE $($o.Trim())"
  }
  $done = [Collections.Generic.List[string]]::new()
  $failedAfterKill = 0
  $loop = [Diagnostics.Stopwatch]::StartNew()
  for ($i = 1; $i -le 400 -and $loop.Elapsed.TotalSeconds -lt $KillAfter + 90; $i++) {
    $killed = $killer.State -ne 'Running'
    if ($i % 4 -eq 0) { $n = "d$i"; Podman run -d --name $n $img sleep 600 *> $null }
    else { $n = "c$i"; Podman create --name $n $img true *> $null }
    if ($LASTEXITCODE -eq 0) { $done.Add($n) } elseif ($killed) { $failedAfterKill++ }
    if ($killed -and $failedAfterKill -ge 2) { break }
  }
  Write-Host "wal: $(Receive-Job $killer -Wait)"
  Write-Host "wal: $($done.Count) commands succeeded before the engine was gone (last: $($done[$done.Count - 1]))"
  if ($done.Count -lt 5) { Fail "only $($done.Count) commands succeeded before the kill" }
  Start-Sleep 2
  $crashFiles = Db-Files
  Write-Host "wal: DB files right after the kill: $crashFiles"
  $md.Add('### Crash test')
  $md.Add('')
  $md.Add("- killed the engine (pid $enginePid) after $KillAfter s with $($done.Count) successful create/run commands; DB files after the kill: $crashFiles")

  $o = Pp $Exe @('start'); if ($LASTEXITCODE -ne 0) { Fail 'start after the kill' }
  $names = @(Podman ps -a --format '{{.Names}}') | ForEach-Object { "$_".Trim() }
  $missing = @($done | Where-Object { $names -notcontains $_ })
  if ($missing.Count) { Fail "containers lost in the crash: $($missing -join ' ')" } else { Write-Host "wal: PASS: all $($done.Count) recorded containers are listed ($($names.Count) in all)" }
  $o = Podman run --rm $img true 2>&1 | Out-String
  $runRc = $LASTEXITCODE
  if ($runRc -ne 0) { Fail "run after the crash: $o" } else { Write-Host 'wal: PASS: podman run works after the crash' }
  $md.Add("- after the next start: $($names.Count) containers listed, $($missing.Count) of the $($done.Count) recorded missing; run after the crash exit $runRc")
  $md.Add("- verdict: $(if ($script:failed) { 'FAIL' } else { 'PASS' })")
}
catch { Fail "script error: $_ at $($_.InvocationInfo.PositionMessage)" }
finally {
  try { Pp $Exe @('stop') | Out-Null } catch {}
  Copy-Item "$(Instance)\logs" "$Out\logs-crash" -Recurse -Force -ErrorAction Continue
  $env:LOCALAPPDATA = $realLocal
  $md | Set-Content "$Out\wal-flush.md"
  Get-Content "$Out\wal-flush.md"
}
if ($script:failed) { Write-Host 'wal: FAIL'; exit 1 }
Write-Host 'wal: PASS'
exit 0
