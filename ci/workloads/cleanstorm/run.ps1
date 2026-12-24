# The cleanup storm of execstress, made deterministic. Each API exec leaves its conmon waiting Podman's 300 s exit delay
# (exit_command_delay) and then running `podman container cleanup --exec`, which takes the container's lock and the
# state DB. In execstress those arrived at the exec rate (about 3/s on the fast runners) while about 1,000 conmons were
# alive, and the engine wedged with 32 tasks in POSIX locks and about 700 in wait4. stubload (idle processes) and
# stubstorm (Go programs started at up to 16/s) did not wedge.
# Here N execs are fired as fast as 8 parallel clients go, all into one container, so their N cleanups fire within the
# same short window 300 s later, all on that container and the DB. Rounds of N = 200, 400, 700. The engine's answer time
# is probed every 15 s through each window, with the host view at its peak.
# Gate (node platform-stub-spin-under-exec-load): no-livelock in every round; no-wedge (the engine does not answer for
# 120 s and still not 240 s after the window) and no-starvation (stubs over 3 cores with runsc under 0.5) for rounds 200
# and 400, and no-engine-death (no runsc panic or Go fatal error) up to the end of round 400. Round 700 sits at a 16 GB
# runner's host-commit limit (node platform-stub-commit-per-process), where a wedge or death can be memory: there all
# three are reported and do not gate.
$img = 'mirror.gcr.io/library/alpine:3.20'
# no-livelock and engine-alive-at-end are Checks; these three are gated by the rounds in the logic below.
$Gated = @('no-wedge', 'no-starvation', 'no-engine-death')
$script:Wedged = $false
$script:Starved = 0
. (Join-Path (Split-Path $WorkloadDir) 'stubload\lib.ps1')
$delay = 300

# N execs of `true` into ctr, 8 clients at a time; returns the seconds it took.
function Exec-Burst([string]$ctr, [int]$n) {
  $t = Get-Date; $live = [Collections.Generic.List[object]]::new(); $started = 0; $failed = 0
  while ($started -lt $n -or $live.Count -gt 0) {
    for ($i = $live.Count - 1; $i -ge 0; $i--) { if ($live[$i].HasExited) { if ($live[$i].ExitCode -ne 0) { $failed++ }; $live.RemoveAt($i) } }
    while ($started -lt $n -and $live.Count -lt 8) { $live.Add((Start-Client $podman @('exec', $ctr, 'true'))); $started++ }
    if (((Get-Date) - $t).TotalSeconds -gt 600) { foreach ($p in $live) { try { $p.Kill() } catch {} }; break }
    Start-Sleep -Milliseconds 20
  }
  [pscustomobject]@{ Secs = [int]((Get-Date) - $t).TotalSeconds; Failed = $failed; Started = $started }
}

Pull $img | Out-Null
foreach ($c in 'cs-a', 'cs-hold') { & $podman rm -f -t 0 $c *> $null }
& $podman run -d --name cs-a $img sleep 100000 | Out-Null
& $podman run -d --name cs-hold $img sleep 100000 | Out-Null
$script:Stalls = @()
$script:VdsoOdd = 0
$sampler = Start-MemSampler
Host-View 'idle'
$rounds = @()
$sizes = @(200, 400, 700)
$gatedRounds = @(200, 400)
$dump = $null
# Per round: whether the engine was wedged by its end, and the starved host views up to it.
$wedgeAt = @{}; $starvedAt = @{}
# Engine deaths: the engine restarts after one, so engine-alive-at-end passes over it (51129860294 died twice and
# passed). A runsc panic or Go fatal error in any engine log of the job is a death.
function Get-Deaths {
  @(Get-ChildItem "$env:LOCALAPPDATA\podman-portable\instances\default\logs\*.err" -ErrorAction SilentlyContinue | ForEach-Object {
    $l = Select-String -Path $_.FullName -Pattern '^(panic: |fatal error: )' | Select-Object -First 1
    if ($l) { "$($_.Name): $($l.Line.Trim())" } })
}
# A Sentry stack dump every minute through round 700 (node gw:platform-commit-edge-stuck-engine), one at a time; the
# background pusher (pusher.ps1) sends a summary of each to a branch, so a lost runner still leaves them.
$script:Periodic = $null
function Periodic-Stacks([string]$tag) {
  if ($script:Periodic -and -not $script:Periodic.HasExited) { return }
  try {
    $eng = Get-Content -Raw "$env:LOCALAPPDATA\podman-portable\instances\default\engine.json" | ConvertFrom-Json
    $script:Periodic = Start-Client $eng.Runsc @('memdump', '-stacks', $eng.ID, (Join-Path $Out "stacks-$tag-$(Get-Date -Format HHmmss)"))
  } catch { Log "periodic stacks ${tag}: $_" }
}
# Deaths by the end of the last gated round run; $null until round 700 starts, then all deaths of the job count.
$gatedDeaths = $null
foreach ($n in $sizes) {
  if ($script:Wedged) { break }
  if ($gatedRounds -notcontains $n) { $gatedDeaths = @(Get-Deaths) }
  $b = Exec-Burst 'cs-a' $n
  Log "burst $n execs into cs-a: $($b.Secs) s, $($b.Failed) failed"
  $end = (Get-Date).AddSeconds($delay + 90 - $b.Secs)
  $worst = 0.0; $k = 0; $peak = $false
  while ((Get-Date) -lt $end) {
    $k++
    Mem-Line "round-$n-probe-$k"
    if ($gatedRounds -notcontains $n -and $k % 4 -eq 1) { Periodic-Stacks "r$n" }
    $r = Run-Bounded $podman @('info', '--format', '{{.Host.Arch}}') 120
    if ($r.Rc -ne 0) { $worst = 999; Log "round ${n}: info did not answer in 120 s at probe $k"; break }
    if ($r.Secs -gt $worst) { $worst = $r.Secs }
    $left = ($end - (Get-Date)).TotalSeconds
    if (-not $peak -and $left -lt 90) { $peak = $true; Host-View "cleanups-$n"; Commit-Map "cleanups-$n" }
    Start-Sleep 15
  }
  if ($worst -ge 999) {
    # A host out of commit can fail this script's own allocations: that is a memory stall.
    $script:LivelockCpu = $false
    $cls = try { Stall-Class "stuck-$n" } catch { Log "stall stuck-${n}: memory (this script: $_)"; 'memory' }
    Host-View "stuck-$n"
    $odd = 0
    if ($cls -eq 'livelock' -or $script:LivelockCpu) {
      $odd = try { Host-Threads "stuck-$n" } catch { Log "threads stuck-${n}: probe failed: $_"; 0 }
      if ($odd -gt 0) { $script:VdsoOdd += $odd }
      # Sentry goroutines and the winstub state; on a wedged engine this can take an hour, so it runs in the background.
      if (-not $dump) {
        $eng = Get-Content -Raw "$env:LOCALAPPDATA\podman-portable\instances\default\engine.json" | ConvertFrom-Json
        $dump = Start-Client $eng.Runsc @('memdump', '-stacks', $eng.ID, (Join-Path $Out "stacks-$n"))
      }
    }
    $script:Stalls += "${n}:$cls$(if ($script:LivelockCpu) { '+livelock-cpu' })$(if ($odd) { "+vdso-odd-$odd" })"
    foreach ($i in 1..4) { Periodic-Stacks "stuck$n"; Start-Sleep 60 }
    $p = Probe "recover-$n" 'cs-hold'
    if ($script:Wedged) {
      Host-View "wedged-$n"; Stall-Class "wedged-$n" | Out-Null; if ($cls -eq 'livelock') { Host-Threads "wedged-$n" }
      # Still stuck after the window (node platform-commit-edge-stuck-engine): the Sentry's goroutines again, whatever the
      # stall's class, once the stubs have had 240 s to go idle; with GODEBUG schedtrace in the engine log (run.ps1).
      $eng = Get-Content -Raw "$env:LOCALAPPDATA\podman-portable\instances\default\engine.json" | ConvertFrom-Json
      $late = Start-Client $eng.Runsc @('memdump', '-stacks', $eng.ID, (Join-Path $Out "stacks-$n-wedged"))
      Log "wedged-${n}: memdump -stacks ended: $($late.WaitForExit(900000))"
    }
  }
  $wedgeAt[$n] = $script:Wedged; $starvedAt[$n] = $script:Starved
  $rounds += "${n}: burst $($b.Secs) s, worst info $worst s"
  Log "round $n done: worst info answer $worst s"
}
$stallText = "stalls: $(if ($script:Stalls) { $script:Stalls -join ' ' } else { 'none' })"
$gw = @($gatedRounds | Where-Object { $wedgeAt[$_] }).Count -eq 0
Result 'no-wedge' $gw "$($rounds -join '; '); $stallText$(if ($script:Wedged -and $gw) { '; wedged in round 700 (info only: host commit)' })"
try { $sampler.Kill() } catch {}
# Fails on a stall classed livelock, and on hot threads caught polling an odd, unchanged vDSO count (a parameter write
# held open) at any stall, also one classed memory.
Check 'no-livelock' (-not ($script:Stalls | Where-Object { $_ -like '*:livelock*' }) -and $script:VdsoOdd -eq 0) "$stallText; hot threads on an odd vDSO count: $($script:VdsoOdd)"
$gs = @($gatedRounds | Where-Object { $starvedAt[$_] -gt 0 }).Count -eq 0
Result 'no-starvation' $gs "$($script:Starved) host views with the stubs over 3 cores and runsc under 0.5 (gated rounds: $(($gatedRounds | ForEach-Object { "$_=$($starvedAt[$_])" }) -join ' '))"
# Gated up to the end of round 400; deaths in round 700 (the host's commit limit, gvisor-windows ADR 0074) are info.
$deaths = @(Get-Deaths)
if ($null -eq $gatedDeaths) { $gatedDeaths = $deaths }
$late = @($deaths | Where-Object { $gatedDeaths -notcontains $_ })
Result 'no-engine-death' ($gatedDeaths.Count -eq 0) "$($gatedDeaths.Count) engine logs with a panic or fatal error in rounds 200-400$(if ($gatedDeaths) { ': ' + ($gatedDeaths -join ' | ') }); round 700 (info only: host commit): $($late.Count)$(if ($late) { ': ' + ($late -join ' | ') })"
if ($dump) {
  $ok = $dump.WaitForExit(2400000)
  Log "memdump -stacks ended: $ok; stacks file: $(@(Get-ChildItem $Out -Filter 'stacks-*.stacks.txt').Name -join ' ')"
  if (-not $ok) { try { $dump.Kill() } catch {} }
}
if ($script:Wedged) { Stop-Wedged } else { Run-Bounded $podman @('rm', '-f', '-t', '0', 'cs-a', 'cs-hold') 300 | Out-Null }
