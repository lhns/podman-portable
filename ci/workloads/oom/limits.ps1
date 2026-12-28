# The resource limits of gvisor-windows ADR 0038 with the engine's own config (no --cgroups flag): memory accounting and the
# cases that must not be killed, pids, cpu, blkio. Dot-sourced by oom/run.ps1 (sees $podman, $py, $alp, Run-Sh, Check).
function Run-Py([string]$file, [string[]]$runArgs, [string[]]$pyArgs) {
  $b = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes(((Get-Content -Raw $file) -replace "`r", '')))
  & $podman run --rm @runArgs $py sh -c "echo $b | base64 -d >/tmp/p.py && exec python -u /tmp/p.py $($pyArgs -join ' ')" 2>&1 | Out-String
}

# --- memory.current follows what a container allocated (1 GB under a 2 GB limit), and reads fast
$o = Run-Py "$WorkloadDir\cgalloc.py" @('--memory', '2g') @('1024')
$rc = $LASTEXITCODE
$row = [regex]::Matches($o, 'CG 1024 (\d+) ([\d.]+)') | Select-Object -First 1
$cur = if ($row) { [double]$row.Groups[1].Value / 1MB } else { -1 }; $ms = if ($row) { [double]$row.Groups[2].Value } else { -1 }
Check 'memory-current-tracks' ($rc -eq 0 -and $cur -ge 900 -and $cur -le 1400 -and $ms -lt 50) "exit $rc; at 1024 MB allocated memory.current $([math]::Round($cur)) MB, read in $ms ms"

# --- what must not be killed under --memory 256m: a 1 GB file written, copied and read (page cache); a sparse 4 GB mapping
& $podman volume rm -f wl-oom-vol *> $null
$o = Run-Sh $alp "$WorkloadDir\filecopy.sh" @('--memory', '256m', '-v', 'wl-oom-vol:/d')
Check 'memory-file-copy-not-killed' ($LASTEXITCODE -eq 0 -and $o -match 'FILECOPY ok') "exit $LASTEXITCODE; $($o.Trim())"
& $podman volume rm -f wl-oom-vol *> $null
$o = Run-Py "$WorkloadDir\sparse.py" @('--memory', '256m') @()
Check 'memory-sparse-not-killed' ($LASTEXITCODE -eq 0 -and $o -match 'SPARSE ok') "exit $LASTEXITCODE; $($o.Trim())"

# --- podman stats shows a container's memory (512 MB held)
& $podman rm -f wl-oom-stats *> $null
$b64 = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes(((Get-Content -Raw "$WorkloadDir\cgalloc.py") -replace "`r", '')))
& $podman run -d --name wl-oom-stats --memory 1g $py sh -c "echo $b64 | base64 -d >/tmp/p.py && exec python -u /tmp/p.py 512 120" *> $null
$seen = Wait-Until 90 { (& $podman logs wl-oom-stats 2>&1 | Out-String) -match 'CAPREACHED' }
$st = (& $podman stats --no-stream --format '{{.MemUsage}}' wl-oom-stats 2>&1 | Out-String).Trim()
$mb = if ($st -match '^([\d.]+)(MB|MiB|GB|GiB)') { [double]$Matches[1] * $(if ($Matches[2] -like 'G*') { 1024 } else { 1 }) } else { 0 }
Check 'memory-stats' ($seen -and $mb -ge 400) "podman stats MemUsage [$st] with 512 MB held (reached: $seen)"
& $podman rm -f wl-oom-stats *> $null

# --- no charge left behind: /libpod_parent's memory.current after the containers above are gone
$o = Run-Sh $alp "$WorkloadDir\tree.sh" @('-v', '/sys/fs/cgroup:/h:ro')
$pc = if ($o -match 'PARENT (\d+)') { [double]$Matches[1] / 1MB } else { -1 }
Check 'memory-no-leak' ($pc -ge 0 -and $pc -lt 64) "after rm: /libpod_parent memory.current $([math]::Round($pc, 1)) MB [$($o.Trim())]"

# --- pids: --pids-limit 20 stops forks
$o = Run-Sh $alp "$WorkloadDir\pids.sh" @('--pids-limit', '20')
$n = if ($o -match 'PIDS (\d+)') { [int]$Matches[1] } else { -1 }
Check 'pids-limit-enforced' ($n -ge 0 -and $n -lt 20) "$n of 50 background sleeps started with --pids-limit 20; $($o.Trim())"

# --- keyrings: 250 processes each join a new session keyring and exit; Linux frees a keyring with its last process, so none
# fails (node sentry-keyring-release; the Sentry kept them all and the 201st failed with EDQUOT).
$o = Run-Py "$WorkloadDir\keyjoin.py" @() @('250')
Check 'keyring-session-release' ($o -match 'KEYJOIN 250 0\b') "250 joins of a new session keyring, one process each: $($o.Trim())"

# --- no zombies in the engine (node engine-zombie-conmon): conmon double-forks, so each container's and exec session's conmon ends
# as a child of the engine's pid 1, which must reap it (ADR 0024: catatonit; Podman as pid 1 left one zombie per container and exec).
& $podman rm -f wl-zomb *> $null
& $podman run -d --name wl-zomb $alp sleep 600 *> $null
for ($i = 0; $i -lt 20; $i++) { & $podman exec wl-zomb true *> $null; & $podman run --rm $alp true *> $null }
& $podman rm -f -t 0 wl-zomb *> $null
Start-Sleep 5
$o = (Run-Sh $alp "$WorkloadDir\zombies.sh" @('--pid', 'host') | Out-String).Trim()
$z = if ($o -match 'ZOMBIES (\d+) (\d+)') { [int]$Matches[1] } else { -1 }
Check 'engine-no-zombies' ($z -eq 0) "after 20 podman exec and 20 podman run --rm (and the containers above): $z zombies in the engine (want 0); $o"

# --- cpu (gvisor-windows ADR 0038: a Windows job per cgroup over the stub processes). A container's CPU is measured as the
# CPU time of the winstub-*.exe processes since it started, sampled every 100 ms (a stub that ends keeps its last
# value), over a window inside the busy time. cpuwork.py N SECS runs N busy processes; WORK counts their loop rounds.
$cpuB64 = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes(((Get-Content -Raw "$WorkloadDir\cpuwork.py") -replace "`r", '')))
$sysB64 = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes(((Get-Content -Raw "$WorkloadDir\syswork.py") -replace "`r", '')))
$nvcpu = [Environment]::ProcessorCount
function Get-Stubs { @([Diagnostics.Process]::GetProcesses() | Where-Object { $_.ProcessName -like 'winstub-*' }) }
function Get-RunscCpu { $t = 0.0; foreach ($p in @(Get-Process runsc -ErrorAction SilentlyContinue)) { try { $t += $p.TotalProcessorTime.TotalSeconds } catch {} }; $t }
Add-Type -TypeDefinition @'
using System; using System.Runtime.InteropServices;
public static class JobQ {
  [DllImport("kernel32.dll", SetLastError = true)] static extern IntPtr OpenProcess(uint a, bool i, int pid);
  [DllImport("kernel32.dll", SetLastError = true)] static extern bool IsProcessInJob(IntPtr p, IntPtr job, out bool r);
  [DllImport("kernel32.dll")] static extern bool CloseHandle(IntPtr h);
  public static bool InJob(int pid) {
    var h = OpenProcess(0x1000, false, pid); if (h == IntPtr.Zero) return false;
    bool r; bool ok = IsProcessInJob(h, IntPtr.Zero, out r); CloseHandle(h); return ok && r;
  }
}
'@

# Runs a container detached ($b64 is the script, $scriptArgs its arguments), samples the stubs while it lives, and returns the
# stub CPU rate in cores over [$w0, $w1] seconds after the start (all stubs, and the ones in a job apart), the whole stub CPU,
# the runsc.exe CPU and the container's log. A stub that exists before the container starts (a spare) counts from a baseline.
function Measure-Container([string]$name, [string[]]$runArgs, [string]$b64, [string]$scriptArgs, [double]$w0, [double]$w1) {
  & $podman rm -f $name *> $null
  $base = @{}; foreach ($s in Get-Stubs) { try { $base[$s.Id] = $s.TotalProcessorTime.TotalSeconds } catch {} }
  $r0 = Get-RunscCpu
  $sw = [Diagnostics.Stopwatch]::StartNew()
  & $podman run -d --name $name @runArgs $py sh -c "echo CG `$(grep -E 'job_|nr_throttled' /sys/fs/cgroup/cpu.stat | tr '\n' ' '); echo $b64 | base64 -d >/tmp/p.py && exec python -u /tmp/p.py $scriptArgs" *> $null
  $cpu = @{}; $inJob = @{}; $snaps = New-Object Collections.Generic.List[object]
  while ($sw.Elapsed.TotalSeconds -lt 90) {
    $t0 = $sw.Elapsed.TotalSeconds
    foreach ($s in Get-Stubs) {
      try {
        $cpu[$s.Id] = $s.TotalProcessorTime.TotalSeconds - $(if ($base.ContainsKey($s.Id)) { $base[$s.Id] } else { 0 })
        if (-not $inJob[$s.Id]) { $inJob[$s.Id] = [JobQ]::InJob($s.Id) }
      } catch {}
    }
    $snaps.Add([pscustomobject]@{ T = ($t0 + $sw.Elapsed.TotalSeconds) / 2; Cpu = $cpu.Clone() })
    if ($sw.Elapsed.TotalSeconds -gt $w1 + 1 -and (& $podman inspect --format '{{.State.Status}}' $name 2>&1 | Out-String).Trim() -eq 'exited') { break }
    Start-Sleep -Milliseconds 50
  }
  $r1 = Get-RunscCpu
  $a = $snaps | Where-Object { $_.T -ge $w0 } | Select-Object -First 1
  $b = $snaps | Where-Object { $_.T -ge $w1 } | Select-Object -First 1
  # The same rate over each 3 s piece of the window, to see whether one burst at an edge decides the result.
  $pieces = for ($t = $w0; $t + 3 -le $w1; $t += 3) {
    $pa = $snaps | Where-Object { $_.T -ge $t } | Select-Object -First 1; $pb = $snaps | Where-Object { $_.T -ge $t + 3 } | Select-Object -First 1
    if ($pa -and $pb -and $pb.T -gt $pa.T) { $v = 0.0; foreach ($k in $pb.Cpu.Keys) { $v += $pb.Cpu[$k] - $(if ($pa.Cpu.ContainsKey($k)) { $pa.Cpu[$k] } else { 0 }) }; [math]::Round($v / ($pb.T - $pa.T), 3) }
  }
  $cores = -1; $jobCores = -1; $top = ''
  if ($a -and $b -and $b.T -gt $a.T) {
    $dt = $b.T - $a.T; $tot = 0.0; $jt = 0.0; $d = @{}
    foreach ($k in $b.Cpu.Keys) { $v = $b.Cpu[$k] - $(if ($a.Cpu.ContainsKey($k)) { $a.Cpu[$k] } else { 0 }); $d[$k] = $v; $tot += $v; if ($inJob[$k]) { $jt += $v } }
    $cores = $tot / $dt; $jobCores = $jt / $dt
    $top = (($d.GetEnumerator() | Sort-Object Value -Descending | Select-Object -First 4 | ForEach-Object { "$($_.Key):$([math]::Round($_.Value / $dt, 2))$(if ($inJob[$_.Key]) { 'j' } else { '' })" }) -join ' ')
  }
  $log = & $podman logs $name 2>&1 | Out-String
  & $podman rm -f $name *> $null
  $whole = 0.0; foreach ($v in $cpu.Values) { $whole += $v }
  [pscustomobject]@{ Cores = $cores; JobCores = $jobCores; Top = $top; Pieces = ($pieces -join ' '); StubCpu = $whole; RunscCpu = $r1 - $r0; Log = $log; Job = [regex]::Match($log, 'CG [^\n]*').Value; Wall = $sw.Elapsed.TotalSeconds; Stubs = $cpu.Count; Samples = $snaps.Count }
}

# N busy processes for 26 s under --cpus C: the container gets min(C, N) cores, within 10 %, over 18 s (5 to 23 s after the start).
# The window was 6 s: 4 processes under 0.5 cores gave 0.496 to 0.551 there (node engine-cpu-cap-4-overshoot); the 3 s pieces show the spread.
foreach ($procs in 1, 4) {
  foreach ($c in 0.5, 1.5) {
    $m = Measure-Container 'wl-cpu' @('--cpus', "$c") $cpuB64 "$procs 26" 5 23
    $want = [math]::Min($c, $procs)
    Check "cpu-cap-$procs-$c" ($m.Cores -ge 0 -and [math]::Abs($m.Cores - $want) -le 0.1 * $want) "--cpus $c with $procs busy processes: $([math]::Round($m.Cores, 3)) cores of stub CPU, $([math]::Round($m.JobCores, 3)) of it in a job (want $want +-10%; 3 s pieces [$($m.Pieces)]; $($m.Stubs) stubs, $($m.Samples) samples, top [$($m.Top)], runsc.exe CPU $([math]::Round($m.RunscCpu, 1)) s, $nvcpu vCPUs); $($m.Log.Trim()); cpu.stat [$($m.Job)]"
  }
}

# --cpuset-cpus 0: one CPU for nproc (the Sentry sets the tasks' masks) and for the stubs (the job's affinity).
$o = (& $podman run --rm --cpuset-cpus 0 $alp nproc 2>&1 | Out-String).Trim()
Check 'cpuset-nproc' ($o -eq '1') "--cpuset-cpus 0: nproc prints [$o] ($nvcpu vCPUs)"
$m = Measure-Container 'wl-cpu' @('--cpuset-cpus', '0') $cpuB64 '2 14' 5 11
Check 'cpuset-cores' ($m.Cores -ge 0 -and $m.Cores -le 1.1) "--cpuset-cpus 0 with 2 busy processes: $([math]::Round($m.Cores, 3)) cores of stub CPU (want at most 1.1); $($m.Log.Trim()); cpu.stat [$($m.Job)]"

# --cpu-shares 400 against 800 (cpu.weight 49 against 83, a job weight 2 against 4): container A starts, its stubs are the ones that
# used more than 0.3 s in the 3 s after +3 s; then B starts and its stubs are the new ones busy in the same kind of window; then
# both run 10 s and the ratio of A's stub CPU to B's is taken (0.5 if the weights are honoured; 1 without shares).
$cpu2B64 = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes(((Get-Content -Raw "$WorkloadDir\cpuwork2.py") -replace "`r", '')))
function Stub-Cpu { $h = @{}; foreach ($s in Get-Stubs) { try { $h[$s.Id] = $s.TotalProcessorTime.TotalSeconds } catch {} }; $h }
function Measure-Shares([string[]]$extra, [int]$procs) {
  $cmd = @($py, 'sh', '-c', "echo $cpu2B64 | base64 -d >/tmp/p.py && exec python -u /tmp/p.py $procs 30")
  & $podman rm -f wl-sh-a wl-sh-b *> $null
  & $podman run -d --name wl-sh-a @extra --cpu-shares 400 @cmd *> $null
  Start-Sleep 3; $s0 = Stub-Cpu; Start-Sleep 3; $s1 = Stub-Cpu
  $ida = @($s1.Keys | Where-Object { $s1[$_] - $(if ($s0.ContainsKey($_)) { $s0[$_] } else { 0 }) -gt 0.3 })
  $sw = [Diagnostics.Stopwatch]::StartNew()
  & $podman run -d --name wl-sh-b @extra --cpu-shares 800 @cmd *> $null
  $bStart = $sw.Elapsed.TotalSeconds
  Start-Sleep 3; $s2 = Stub-Cpu; Start-Sleep 3; $s3 = Stub-Cpu
  $idb = @($s3.Keys | Where-Object { ($ida -notcontains $_) -and ($s3[$_] - $(if ($s2.ContainsKey($_)) { $s2[$_] } else { 0 }) -gt 0.1) })
  Start-Sleep 10
  $s4 = Stub-Cpu
  $ca = 0.0; foreach ($k in $ida) { if ($s4.ContainsKey($k) -and $s3.ContainsKey($k)) { $ca += $s4[$k] - $s3[$k] } }
  $cb = 0.0; foreach ($k in $idb) { if ($s4.ContainsKey($k) -and $s3.ContainsKey($k)) { $cb += $s4[$k] - $s3[$k] } }
  $w = (@('wl-sh-a', 'wl-sh-b') | ForEach-Object { (& $podman exec $_ cat /sys/fs/cgroup/cpu.weight 2>&1 | Out-String).Trim() }) -join '/'
  & $podman rm -f wl-sh-a wl-sh-b *> $null
  [pscustomobject]@{ Ratio = $ca / [math]::Max($cb, 0.01); BStart = $bStart; A = $ca / 10; B = $cb / 10; StubsA = $ida.Count; StubsB = $idb.Count; Weights = $w }
}
foreach ($v in @(@('cpu-shares-cpu0', @('--cpuset-cpus', '0'), 2), @('cpu-shares-all', @(), 8))) {
  $m = Measure-Shares $v[1] $v[2]
  # Container B starts while A's busy processes hold the CPUs: a stub's exit must not hold up the process that
  # released it (gw:platform-kill-waits-for-exit: 12 s with the release waiting for the exit event).
  Check "$($v[0])-start" ($m.BStart -le 5) "podman run -d of container B while A's $($v[2]) busy processes run: $([math]::Round($m.BStart, 2)) s (want at most 5)"
  Check $v[0] ($m.Ratio -ge 0.35 -and $m.Ratio -le 0.65) "--cpu-shares 400 against 800$(if ($v[1].Count) { ' on CPU 0' }), $($v[2]) busy processes each: stub CPU A $([math]::Round($m.A, 2)) cores ($($m.StubsA) stubs), B $([math]::Round($m.B, 2)) cores ($($m.StubsB) stubs), A/B $([math]::Round($m.Ratio, 2)) (want 0.35 to 0.65), cpu.weight $($m.Weights), $nvcpu vCPUs"
}

# Not a check: the Sentry's system-call work runs on runsc.exe threads outside the job, so a system-call loop is not capped
# like compute is. Stub CPU against runsc.exe CPU over the whole run, uncapped and under --cpus 0.5.
foreach ($c in @($null, '0.5')) {
  $extra = if ($c) { @('--cpus', $c) } else { @() }
  $m = Measure-Container 'wl-cpu' $extra $sysB64 '12' 3 9
  $calls = [regex]::Match($m.Log, 'CALLS (\d+)').Groups[1].Value
  Skip "syscall-gap-$(if ($c) { $c } else { 'free' })" "getppid loop for 12 s$(if ($c) { " under --cpus $c" } else { ' uncapped' }): $calls calls, stub CPU $([math]::Round($m.Cores, 2)) cores in the window, whole run: stubs $([math]::Round($m.StubCpu, 1)) s, runsc.exe $([math]::Round($m.RunscCpu, 1)) s over $([math]::Round($m.Wall, 1)) s"
}

# --- blkio: --blkio-weight starts (stored, not enforced); device limits are refused by Podman (no block devices)
$o = (& $podman run --rm --blkio-weight 300 $alp echo ok 2>&1 | Out-String).Trim()
# The warning (stderr) and ok (stdout) may come in either order.
Check 'blkio-weight-starts' ($o -match '(?m)^ok\s*$') "podman run --blkio-weight 300 -> [$o]"

# --- the file cache (gvisor-windows ADR 0038): the page cache a container filled is evicted when the engine goes quiet and
# bounded by RUNSC_FILE_CACHE_MAX. A volume's data is served by the gofer, which caches what the guest reads in the memory file.
$fileCmd = 'dd if=/dev/zero of=/d/f bs=1M count=2048 2>/dev/null; sync; cat /d/f >/dev/null; echo done'
function Get-RunscMb { $p = @(Get-Process runsc -ErrorAction SilentlyContinue); "ws $([int](($p | Measure-Object WorkingSet64 -Sum).Sum / 1MB)) priv $([int](($p | Measure-Object PrivateMemorySize64 -Sum).Sum / 1MB))" }
function Time-Start([int]$n) { (1..$n | ForEach-Object { $t = Get-Date; $null = & $podman run --rm $alp true 2>&1; [int]((Get-Date) - $t).TotalMilliseconds }) -join '/' }

# returned: the commit before, at the container's exit and 15, 30, 60 s later; a sanity check only (the Sentry's own cache
# release is judged by file-cache-bound below): PASS if within 1000 MB of before at 60 s, as 2 GB still held is +1500 or more. Host
# commit drifts by itself (the residual ranged -193 to +234 MB over 12 runs, so it is noise both ways); 2 GB held is +1500 to +1800.
& $podman volume rm -f wl-oom-pc *> $null
$ms0 = Time-Start 3
Start-Sleep 30
$c0 = Get-CommitMb
$o = (& $podman run --rm -v wl-oom-pc:/d $alp sh -c $fileCmd 2>&1 | Out-String).Trim()
$pts = @("end:$(Get-CommitMb)"); $sw = [Diagnostics.Stopwatch]::StartNew()
foreach ($at in 15, 30, 60) { while ($sw.Elapsed.TotalSeconds -lt $at) { Start-Sleep 1 }; $pts += "${at}s:$(Get-CommitMb)" }
$c60 = [int]($pts[-1] -replace '.*:', '')
Check 'file-cache-returned' ($o -match 'done' -and $c60 -le $c0 + 1000) "host commit before $c0 MB; after the container wrote and read 2 GB on a volume: $($pts -join ' ') MB (want within 1000 MB of before at 60 s, got $($c60 - $c0) MB more); runsc $(Get-RunscMb); out [$o]"
$ms1 = Time-Start 3
Skip 'cold-start-after-eviction' "podman run --rm alpine true, ms: before the 2 GB container $ms0; after its cache was evicted $ms1 (first is the cold one)"
& $podman volume rm -f wl-oom-pc *> $null

# dirty: pages the guest wrote in the cache are written back before they are evicted. A 64 MB file is read (cached), 16 MB of
# it overwritten in place (dirty in the cache), then the container idles 40 s (the engine evicts) and checks the file again.
$dirty = 'dd if=/dev/urandom of=/d/g bs=1M count=64 2>/dev/null; cat /d/g >/dev/null; dd if=/dev/urandom of=/d/g bs=1M count=16 seek=8 conv=notrunc 2>/dev/null; a=$(md5sum /d/g | cut -c1-32); sleep 40; b=$(md5sum /d/g | cut -c1-32); [ $a = $b ] && echo DIRTYOK $a || echo DIRTYLOST $a $b'
$o = (& $podman run --rm -v wl-oom-pcd:/d $alp sh -c $dirty 2>&1 | Out-String).Trim()
Check 'file-cache-dirty-kept' ($o -match 'DIRTYOK') "written back before eviction: [$o]"
& $podman volume rm -f wl-oom-pcd *> $null

# bound: with RUNSC_FILE_CACHE_MAX at 512 MB, the Sentry's own file cache (the memory file's page-cache pages, from
# `runsc memdump`, which RUNSC_MEM_DUMP=1 allows; /proc/meminfo does not count them on Windows) is back under the bound when a container has written and read 2 GB, and released once the engine is
# quiet. Host commit is printed with a sanity bound only: it also holds dirty pages until writeback (the peak comes at sync, about
# +350 to +750 MB, rewrite modes higher; diag-cache runs 47162413875, 47162435703), so it is no measure of the bound itself.
$env:RUNSC_FILE_CACHE_MAX = '536870912'; $env:RUNSC_MEM_DUMP = '1'
$up = Restart-Engine
if (-not $up) { Check 'file-cache-bound' $false 'the engine did not come back with RUNSC_FILE_CACHE_MAX=512 MB' }
else {
  & $podman rm -f wl-oom-bound *> $null
  $eng = Get-Content -Raw "$env:LOCALAPPDATA\podman-portable\instances\default\engine.json" | ConvertFrom-Json
  $dumpDir = Join-Path $env:TEMP 'wl-oom-memdump'; New-Item -ItemType Directory -Force $dumpDir | Out-Null
  function Get-CacheMb {
    $pre = Join-Path $dumpDir "d$([Environment]::TickCount64)"
    & $eng.Runsc memdump $eng.ID $pre *> $null
    $m = [regex]::Match((Get-Content -Raw "$pre.txt" -ErrorAction SilentlyContinue), 'page cache (\d+) MB')
    Remove-Item "$pre*" -ErrorAction SilentlyContinue
    if ($m.Success) { [int]$m.Groups[1].Value } else { -1 }
  }
  Start-Sleep 20
  $k0 = Get-CacheMb; $c0 = Get-CommitMb; $peak = $c0; $kPeak = $k0
  & $podman run -d --name wl-oom-bound -v wl-oom-pcb:/d $alp sh -c $fileCmd *> $null
  $sw = [Diagnostics.Stopwatch]::StartNew(); $st = ''; $nextK = 0
  while ($sw.Elapsed.TotalSeconds -lt 300) {
    # memdump is work in the Sentry: sampled every 5 s, not every pass.
    $peak = [math]::Max($peak, (Get-CommitMb))
    if ($sw.Elapsed.TotalSeconds -ge $nextK) { $kPeak = [math]::Max($kPeak, (Get-CacheMb)); $nextK = $sw.Elapsed.TotalSeconds + 5 }
    $st = (& $podman inspect --format '{{.State.Status}}' wl-oom-bound 2>&1 | Out-String).Trim()
    if ($st -in 'exited', 'stopped', 'dead') { break }
  }
  $kEnd = Get-CacheMb
  $o = (& $podman logs wl-oom-bound 2>&1 | Out-String).Trim()
  & $podman rm -f wl-oom-bound *> $null
  # The eviction runs once the engine has been quiet a while (ADR 0033's detector); a memdump is activity, so the engine is
  # left alone 30 s between looks, up to 150 s.
  $kQuiet = -1; $d = (Get-Date).AddSeconds(150)
  do { Start-Sleep 30; $kQuiet = Get-CacheMb } while ($kQuiet -gt $k0 + 64 -and (Get-Date) -lt $d)
  $ok = $o -match 'done' -and $k0 -ge 0 -and $kEnd -ge 0 -and $kEnd -le 512 + 64 -and $kQuiet -le $k0 + 64 -and $peak - $c0 -lt 1500
  Check 'file-cache-bound' $ok "RUNSC_FILE_CACHE_MAX=512 MB, a container wrote and read 2 GB: Sentry file cache before $k0 MB, peak $kPeak MB, at the container's exit $kEnd MB (want at most 576), when quiet $kQuiet MB (want within 64 MB of before); host commit +$($peak - $c0) MB at the peak (sanity bound +1500); ended after $([int]$sw.Elapsed.TotalSeconds) s; out [$o]"
  & $podman volume rm -f wl-oom-pcb *> $null
}
Remove-Item Env:RUNSC_FILE_CACHE_MAX, Env:RUNSC_MEM_DUMP -ErrorAction SilentlyContinue
$null = Restart-Engine

# --- warnings for flags the engine accepts but does not enforce (gvisor-windows ADR 0038): the Sentry writes one line each to the
# container's own stderr, seen by podman run, podman logs and the Docker API. Containers without such flags print nothing extra.
$wBlk = 'gvisor-windows: --blkio-weight is not enforced'
function Get-Out([scriptblock]$run) { ((& $run 2>&1 | Out-String) -replace "`r", '').Trim() }
$o = Get-Out { & $podman run --rm --cpu-shares 512 $alp true }
Check 'warn-cpu-shares-none' ($o -notmatch 'not enforced') "podman run --cpu-shares 512 alpine true (enforced as a job weight): [$o]"
& $podman rm -f wl-warn *> $null
& $podman run -d --name wl-warn --blkio-weight 300 $alp sleep 2 *> $null
$null = Wait-Until 30 { (& $podman inspect --format '{{.State.Status}}' wl-warn 2>&1 | Out-String).Trim() -in 'exited', 'stopped' }
$o = Get-Out { & $podman logs wl-warn }
Check 'warn-logs' ($o -match [regex]::Escape($wBlk)) "podman logs of a detached --blkio-weight 300 container: [$o]"
& $podman rm -f wl-warn *> $null
$o = Get-Out { & $podman run --rm --blkio-weight 300 $alp true }
Check 'warn-blkio' ($o -match [regex]::Escape($wBlk)) "podman run --blkio-weight 300: [$o]"
$o = Get-Out { & $podman run --rm --memory-reservation 64m $alp true }
Check 'warn-reservation' ($o -match [regex]::Escape('gvisor-windows: --memory-reservation is not enforced')) "podman run --memory-reservation 64m: [$o]"
$o = Get-Out { & $podman run --rm $alp echo hi }
Check 'warn-none' ($o -ceq 'hi') "podman run --rm alpine echo hi: [$o]"
$o = Get-Out { & $podman run --rm --memory 256m --cpus 1 --pids-limit 50 $alp echo hi }
# Podman's own swap notice for --memory (not ours) is not counted.
$o = ($o -split "`n" | Where-Object { $_ -notmatch 'swap' }) -join "`n"
Check 'warn-none-enforced' ($o -ceq 'hi') "podman run --memory 256m --cpus 1 --pids-limit 50 (all enforced): [$o]"
$o = Get-Out { & $docker run --rm --blkio-weight 300 $alp true }
Check 'warn-docker-api' ($o -match [regex]::Escape($wBlk)) "docker run --blkio-weight 300 alpine true: [$o]"
