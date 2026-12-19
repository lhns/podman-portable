# Exec and attach stress (diagnosis of the v0.9.0 candidate's hang: an exec whose output arrived but whose end never did,
# acceptance ci 50420457736; and a compose attach that lost its tail, ci 50426417048). Info only, except that a hang or a
# short stream is a FAIL, so a red job is a reproduction.
#  A: short podman execs in two running containers (the isolation step's commands), before and after an engine restart.
#  B: short-lived containers printing 40 lines, attached by docker run and podman run, and the acceptance's compose project.
# On the first hangs (client timeout) the engine is snapshotted before anything is cleaned up: the process table and
# conmon's state (snap.sh, --pid host), the exec sessions over the API, runsc memdump -stacks; at the end Podman's goroutines
# (SIGQUIT, into the engine log) when anything hung.
# A wedged engine (a hang after which podman info does not answer in 60 s; runs 50440622538, 50440631621) ends every loop,
# and the engine is killed, so the job ends well inside its 180 min. Every 150 execs the engine's process counts and the
# host's (per image name: processes, threads, CPU) are logged, to see what piles up before a wedge.
$img = 'mirror.gcr.io/library/alpine:3.20'
$nginx = 'mirror.gcr.io/library/nginx:alpine'
$minA = 20
$minB = 10
$hangSec = 60
$script:Hangs = 0
$script:Snaps = 0
$script:Wedged = $false
$sock = "$env:LOCALAPPDATA\podman-portable\instances\default\sock\podman.sock"

# Runs a client with a hard timeout without a job per call: returns Rc (124 on timeout), Out, Secs. On timeout the client
# is left running until Snap has looked, then killed.
function Run-Client([string]$exe, [string[]]$a, [int]$sec, [string]$tag) {
  $psi = [Diagnostics.ProcessStartInfo]::new($exe)
  foreach ($x in $a) { $psi.ArgumentList.Add($x) }
  $psi.RedirectStandardOutput = $true; $psi.RedirectStandardError = $true; $psi.UseShellExecute = $false
  $t = Get-Date
  $p = [Diagnostics.Process]::Start($psi)
  $so = $p.StandardOutput.ReadToEndAsync(); $se = $p.StandardError.ReadToEndAsync()
  if ($p.WaitForExit($sec * 1000)) {
    $p.WaitForExit()
    return [pscustomobject]@{ Rc = $p.ExitCode; Out = ($so.Result + $se.Result); Secs = ((Get-Date) - $t).TotalSeconds }
  }
  $script:Hangs++
  Log "HANG $tag after $sec s: $exe $($a -join ' ')"
  Snap $tag
  try { $p.Kill($true) } catch {}
  $p.WaitForExit(10000) | Out-Null
  if (-not $script:Wedged -and (Run-ClientNoSnap $podman @('info', '--format', '{{.Host.Arch}}') 60).Rc -ne 0) {
    $script:Wedged = $true
    Log "WEDGED after ${tag}: podman info does not answer"
    Host-View "wedged-$tag"
  }
  $o = try { $so.Result + $se.Result } catch { '' }
  [pscustomobject]@{ Rc = 124; Out = "TIMEOUT; output so far: $o"; Secs = ((Get-Date) - $t).TotalSeconds }
}

# Host processes per image name: count, threads, CPU seconds, and the CPU used in the next 10 s (who has the CPU).
function Host-View([string]$tag) {
  $a = @{}; foreach ($p in Get-Process) { $a[$p.Id] = $p.TotalProcessorTime.TotalSeconds }
  Start-Sleep 10
  $rows = Get-Process | Group-Object ProcessName | ForEach-Object {
    $d = 0.0; foreach ($p in $_.Group) { if ($a.ContainsKey($p.Id)) { $d += $p.TotalProcessorTime.TotalSeconds - $a[$p.Id] } }
    [pscustomobject]@{ Name = $_.Name; N = $_.Count; Threads = ($_.Group | Measure-Object -Sum { $_.Threads.Count }).Sum; Cpu10s = [math]::Round($d, 1) }
  } | Sort-Object Cpu10s -Descending | Select-Object -First 8
  Log "host ${tag}: $(($rows | ForEach-Object { "$($_.Name) n=$($_.N) thr=$($_.Threads) cpu10s=$($_.Cpu10s)" }) -join '; ')"
}
# The Sentry's cumulative GVISOR_PROFSTATS counters (runsc memdump, bounded), to prof-<n>-<tag>.txt: consecutive files give
# what ran between them (text cache hits and misses, %fs sites patched and their time). The heap profile is not kept.
$script:Profs = 0
function Prof-Dump([string]$tag) {
  if ($script:Wedged) { return }
  $script:Profs++
  $pre = Join-Path $Out ('prof-{0:d3}-{1}' -f $script:Profs, $tag)
  try {
    $eng = Get-Content -Raw "$env:LOCALAPPDATA\podman-portable\instances\default\engine.json" | ConvertFrom-Json
    $r = Run-ClientNoSnap $eng.Runsc @('memdump', $eng.ID, $pre) 60
    Remove-Item "$pre.heap.pprof" -ErrorAction SilentlyContinue
    $n = @(Get-Content "$pre.txt" -ErrorAction SilentlyContinue | Where-Object { $_ -match '^PROFSTATS' }).Count
    Log "prof ${tag}: rc $($r.Rc), $n counter lines"
  } catch { Log "prof ${tag} failed: $_" }
}
# The engine's processes by name (comm), and how many are zombies.
function Engine-Count([string]$tag) {
  $r = Run-ClientNoSnap $podman @('run', '--rm', '--pid', 'host', $img, 'sh', '-c',
    'for f in /proc/[0-9]*/stat; do l=$(cat $f 2>/dev/null) || continue; c=${l#*(}; c=${c%%)*}; r=${l##*) }; echo "$c ${r%% *}"; done | sort | uniq -c | sort -rn | head -12 | tr "\n" ";"') 60
  Log "engine ${tag}: rc $($r.Rc) $($r.Out.Trim())"
}

function Api([string]$path) {
  (& curl.exe -s --max-time 20 --unix-socket $sock "http://d/v6.2.0/libpod/$path" 2>&1 | Out-String).Trim()
}

# The first 3 hangs: engine processes, exec sessions, Sentry stacks.
function Snap([string]$tag) {
  if ($script:Snaps -ge 3) { return }
  $script:Snaps++
  $pre = Join-Path $Out "snap$($script:Snaps)-$tag"
  "== $tag at $(Get-Date -Format o)" | Set-Content "$pre.txt"
  Host-View $tag
  # Sentry stacks first (the first hang only: a wedged Sentry takes an hour for them): the other probes start processes.
  if ($script:Snaps -eq 1) { try {
    $eng = Get-Content -Raw "$env:LOCALAPPDATA\podman-portable\instances\default\engine.json" | ConvertFrom-Json
    $r = Run-ClientNoSnap $eng.Runsc @('memdump', '-stacks', $eng.ID, $pre) 180
    "== memdump rc $($r.Rc) $($r.Out)" | Add-Content "$pre.txt"
  } catch { "memdump failed: $_" | Add-Content "$pre.txt" } }
  # Timed: an inspect waits for the container lock, which a stuck exec start may hold.
  foreach ($c in 'es-a', 'es-b') {
    $r = Run-ClientNoSnap $podman @('inspect', '--format', '{{.State.Status}} {{json .ExecIDs}}', $c) 30
    "== $c rc $($r.Rc): $($r.Out.Trim())" | Add-Content "$pre.txt"
    foreach ($id in [regex]::Matches($r.Out, '[0-9a-f]{64}').Value) { "exec $id`: $(Api "exec/$id/json")" | Add-Content "$pre.txt" }
  }
  $b64 = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes(((Get-Content -Raw "$WorkloadDir\snap.sh") -replace "`r", '')))
  $r = Run-ClientNoSnap $podman @('run', '--rm', '--pid', 'host', '--privileged', $img, 'sh', '-c', "echo $b64 | base64 -d >/tmp/s.sh && sh /tmp/s.sh") 120
  "== snap.sh rc $($r.Rc)`n$($r.Out)" | Add-Content "$pre.txt"
  Log "snapshot $pre (stacks: $(Test-Path "$pre.stacks.txt"))"
}
function Run-ClientNoSnap([string]$exe, [string[]]$a, [int]$sec) {
  $psi = [Diagnostics.ProcessStartInfo]::new($exe)
  foreach ($x in $a) { $psi.ArgumentList.Add($x) }
  $psi.RedirectStandardOutput = $true; $psi.RedirectStandardError = $true; $psi.UseShellExecute = $false
  $p = [Diagnostics.Process]::Start($psi)
  $so = $p.StandardOutput.ReadToEndAsync(); $se = $p.StandardError.ReadToEndAsync()
  if (-not $p.WaitForExit($sec * 1000)) { try { $p.Kill($true) } catch {}; return [pscustomobject]@{ Rc = 124; Out = 'TIMEOUT' } }
  $p.WaitForExit()
  [pscustomobject]@{ Rc = $p.ExitCode; Out = ($so.Result + $se.Result) }
}

function Start-Pair {
  foreach ($c in 'es-a', 'es-b') {
    & $podman rm -f -t 0 $c *> $null
    & $podman run -d --name $c $img sleep 7200 | Out-Null
  }
}

# A: the isolation step's execs, round robin, for $min minutes. Returns "n execs, h hangs, f wrong output, slowest s".
function Loop-A([string]$phase, [int]$min) {
  Start-Pair
  $cmds = @(
    @('es-a', 'readlink', '/proc/self/ns/pid'), @('es-b', 'readlink', '/proc/self/ns/pid'),
    @('es-a', 'readlink', '/proc/self/ns/mnt'), @('es-b', 'readlink', '/proc/self/ns/mnt'),
    @('es-a', 'sh', '-c', 'echo secret >/tmp/only-a'), @('es-b', 'sh', '-c', 'ls /proc | grep -c "^[0-9]"'),
    @('es-b', 'test', '-e', '/tmp/only-a'), @('es-a', 'true'))
  $n = 0; $h0 = $script:Hangs; $bad = 0; $slow = 0.0; $d = (Get-Date).AddMinutes($min); $times = @()
  while (-not $script:Wedged -and (Get-Date) -lt $d) {
    if ($n % 150 -eq 0) { Engine-Count "A-$phase-$n"; Host-View "A-$phase-$n"; Prof-Dump "A-$phase-$n" }
    $c = $cmds[$n % $cmds.Count]; $n++
    $r = Run-Client $podman (@('exec') + $c) $hangSec "A-$phase-$n"
    $times += $r.Secs
    if ($r.Secs -gt $slow) { $slow = $r.Secs }
    if ($r.Rc -eq 124) { continue }
    $want = switch ($c[1]) { 'readlink' { $r.Rc -eq 0 -and $r.Out -match ':\[\d+\]' } 'test' { $r.Rc -eq 1 } default { $r.Rc -eq 0 } }
    if (-not $want) { $bad++; if ($bad -le 5) { Log "A-$phase-$n unexpected: rc $($r.Rc) $($r.Out.Trim())" } }
  }
  $h = $script:Hangs - $h0
  $med = ($times | Sort-Object)[[int]($times.Count / 2)]
  Check "exec-$phase" ($h -eq 0 -and $bad -eq 0) "$n execs in $min min, $h hung over $hangSec s$(if ($script:Wedged) { ', engine wedged' }), $bad unexpected, median $([math]::Round($med, 2)) s, slowest $([math]::Round($slow, 1)) s"
}

# B: attach to short-lived containers (40 lines then exit) with docker run and podman run, and the compose project.
function Loop-B([int]$min) {
  $script = 'i=0; while [ $i -lt 40 ]; do echo "line $i"; i=$((i+1)); done'
  $d = (Get-Date).AddMinutes($min)
  $stat = @{ docker = @(0, 0, 0); podman = @(0, 0, 0) }   # runs, hangs, short
  $k = 0
  while (-not $script:Wedged -and (Get-Date) -lt $d) {
    foreach ($cli in 'docker', 'podman') {
      $k++
      $exe = if ($cli -eq 'docker') { $docker } else { $podman }
      $h0 = $script:Hangs
      $r = Run-Client $exe @('run', '--rm', $img, 'sh', '-c', $script) $hangSec "B-$cli-$k"
      $s = $stat[$cli]; $s[0]++
      if ($script:Hangs -gt $h0) { $s[1]++; continue }
      $lines = @($r.Out -split "`n" | Where-Object { $_ -match '^line \d+' }).Count
      if ($r.Rc -ne 0 -or $lines -ne 40) { $s[2]++; if ($s[2] -le 5) { Log "B-$cli-$k short: rc $($r.Rc), $lines lines; tail: $(($r.Out.Trim() -split "`n" | Select-Object -Last 2) -join ' / ')" } }
    }
  }
  foreach ($cli in 'docker', 'podman') {
    $s = $stat[$cli]
    Check "attach-$cli-run" ($s[1] -eq 0 -and $s[2] -eq 0) "$($s[0]) runs of 40 lines, $($s[1]) hung, $($s[2]) short or failed"
  }
}

# The acceptance's compose project (step 8): the cli service's wget output must reach compose up whole (</html>).
function Loop-Compose([int]$runs) {
  $dir = Join-Path $Out 'compose'; New-Item -ItemType Directory -Force $dir | Out-Null
  @'
services:
  web:
    image: mirror.gcr.io/library/nginx:alpine
  cli:
    image: mirror.gcr.io/library/alpine:3.20
    command: ["sh","-c","for i in 1 2 3 4 5 6 7 8 9 10; do wget -qO- http://web:80/ && exit 0; sleep 1; done; exit 1"]
    depends_on: [web]
'@ | Set-Content "$dir\compose.yaml"
  $n = 0; $hung = 0; $short = 0; $failed = 0
  for ($i = 1; $i -le $runs -and -not $script:Wedged; $i++) {
    $n++; $h0 = $script:Hangs
    $r = Run-Client $docker @('compose', '-p', 'es', '-f', "$dir\compose.yaml", 'up', '--abort-on-container-exit', '--exit-code-from', 'cli') 180 "compose-$i"
    if ($script:Hangs -gt $h0) { $hung++ }
    elseif ($r.Rc -ne 0) { $failed++; if ($failed -le 3) { Log "compose-$i exit $($r.Rc)" } }
    elseif ($r.Out -notmatch 'cli-1\s+\|\s+</html>') {
      $short++
      if ($short -le 3) { $r.Out | Set-Content "$dir\short-$i.log"; Log "compose-${i}: no </html> from cli ($(@($r.Out -split "`n" | Where-Object { $_ -match 'cli-1\s+\|' }).Count) cli lines)" }
    }
    Run-ClientNoSnap $docker @('compose', '-p', 'es', '-f', "$dir\compose.yaml", 'down', '-v') 120 | Out-Null
  }
  Check 'compose-attach-tail' ($hung -eq 0 -and $short -eq 0 -and $failed -eq 0) "$n compose up runs: $hung hung, $short without the tail of cli's output, $failed failed"
}

Pull $img | Out-Null
Pull $nginx | Out-Null
Engine-Count 'start'
Prof-Dump 'start'
Loop-A 'fresh' $minA
Prof-Dump 'after-A-fresh'
if (-not $script:Wedged) { Loop-B $minB }
Prof-Dump 'after-B'
if (-not $script:Wedged) { Loop-Compose 15 }
if (-not $script:Wedged) {
  Check 'engine-restart' (Restart-Engine) 'stop and start between the phases'
  Prof-Dump 'restarted'
  Loop-A 'restarted' $minA
  Prof-Dump 'after-A-restarted'
}
Log "hangs in total: $($script:Hangs), wedged: $($script:Wedged)"
if ($script:Wedged) {
  Check 'engine-not-wedged' $false 'see the WEDGED and host lines of the log'
  # Bounded: the launcher's stop, then the engine's processes (this user's own) killed, so run.ps1's end check starts a new one.
  $r = Run-ClientNoSnap $Exe @('stop') 120
  Log "stop of the wedged engine: rc $($r.Rc)"
  if ($r.Rc -ne 0) { Get-Process | Where-Object { $_.ProcessName -match 'runsc|winstub|stub' } | ForEach-Object { Log "kill $($_.ProcessName) $($_.Id)"; Stop-Process -Id $_.Id -Force -ErrorAction SilentlyContinue } }
} elseif ($script:Hangs -gt 0) {
  foreach ($c in 'es-a', 'es-b') { & $podman rm -f -t 0 $c *> $null }
  # Podman's goroutines go to its stderr, the engine log; the engine is restarted after, for the end check.
  $r = Run-ClientNoSnap $podman @('run', '--rm', '--pid', 'host', '--privileged', $img, 'sh', '-c',
    'for d in /proc/[0-9]*; do tr "\0" " " < $d/cmdline 2>/dev/null | grep -q "^podman --log-level=info system service" && { echo "podman ${d#/proc/}"; kill -QUIT ${d#/proc/}; }; done') 60
  Log "SIGQUIT to the service: $($r.Out.Trim())"
  Start-Sleep 5
  Restart-Engine | Out-Null
} else {
  foreach ($c in 'es-a', 'es-b') { & $podman rm -f -t 0 $c *> $null }
}
