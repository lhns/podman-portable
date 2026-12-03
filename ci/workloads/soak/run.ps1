# Soak: the engine stays up for $SoakMinutes with a web container and a worker (volume I/O, container-to-container DNS)
# while Windows polls the published port, exec, ps and fresh containers every minute. Latency and runsc memory go to $Out.
$ci = [Globalization.CultureInfo]::InvariantCulture
$web = 'wl-soak-web'; $wk = 'wl-soak-work'; $net = 'wl-soak-net'; $vol = 'wl-soak-vol'
$ok1 = (Pull 'docker.io/library/nginx:alpine'); $ok2 = (Pull 'docker.io/library/alpine:3.20')
if ($ok1 -and $ok2) {
  function Get-Runsc { # summed working set and private bytes (MB) of all runsc.exe processes
    $p = @(Get-Process runsc -ErrorAction SilentlyContinue)
    $ws = ($p | Measure-Object WorkingSet64 -Sum).Sum; $pb = ($p | Measure-Object PrivateMemorySize64 -Sum).Sum
    [pscustomobject]@{ N = $p.Count; Ws = [math]::Round(([double]$ws) / 1MB, 1); Priv = [math]::Round(([double]$pb) / 1MB, 1) }
  }
  function Time-Cmd([scriptblock]$b) { # returns seconds, output and exit code
    $sw = [Diagnostics.Stopwatch]::StartNew()
    $o = & $b 2>&1 | Out-String
    $rc = $LASTEXITCODE
    $sw.Stop()
    [pscustomobject]@{ Secs = $sw.Elapsed.TotalSeconds; Out = $o.Trim(); Rc = $rc }
  }
  # SoakLimits (run.ps1 -SoakLimits true): both containers run with --memory 256m --cpus 0.5 and their cgroup charge is recorded.
  $lim = $SoakLimits -eq 'true'
  $limArgs = if ($lim) { @('--memory', '256m', '--cpus', '0.5') } else { @() }
  function Get-CommitMb { $o = Get-CimInstance Win32_OperatingSystem; [math]::Round(([double]$o.TotalVirtualMemorySize - $o.FreeVirtualMemory) / 1024, 0) }
  function Get-CgFile([string]$c, [string]$f) { (& $podman exec $c cat "/sys/fs/cgroup/$f" 2>&1 | Out-String).Trim() }
  function Get-CurMb([string]$c) { $v = Get-CgFile $c 'memory.current'; if ($v -match '^\d+$') { [math]::Round([double]$v / 1MB, 1) } else { $null } }
  # The engine's parent cgroup charge (MB, or -1), read from a fresh container as in oom/limits.ps1's memory-no-leak.
  function Get-ParentMb { $o = & $podman run --rm -v /sys/fs/cgroup:/h:ro $imgAlpine cat /h/libpod_parent/memory.current 2>&1 | Out-String; if ($o.Trim() -match '^\d+$') { [math]::Round([double]$o.Trim() / 1MB, 1) } else { -1 } }
  function Get-Mean($v) { $v = @($v | Where-Object { $null -ne $_ }); if ($v.Count) { ($v | Measure-Object -Average).Average } else { $null } }
  $b64 = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes(((Get-Content -Raw "$WorkloadDir\work.sh") -replace "`r", '')))
  $imgAlpine = 'docker.io/library/alpine:3.20'
  try {
    foreach ($c in $web, $wk) { & $podman rm -f $c *> $null }
    & $podman network rm $net *> $null; & $podman volume rm -f $vol *> $null
    & $podman network create $net *> $null
    & $podman volume create $vol *> $null
    $o = & $podman run -d --name $web --network $net @limArgs -p 127.0.0.1:18090:80 docker.io/library/nginx:alpine 2>&1 | Out-String
    Check 'soak-start-web' ($LASTEXITCODE -eq 0) $o.Trim()
    $o = & $podman run -d --name $wk --network $net @limArgs -v "${vol}:/v" --log-driver k8s-file $imgAlpine sh -c "echo $b64 | base64 -d >/tmp/w.sh && sh /tmp/w.sh" 2>&1 | Out-String
    Check 'soak-start-work' ($LASTEXITCODE -eq 0) $o.Trim()
    if ($lim) {
      $lv = foreach ($c in $web, $wk) { "$c memory.max=$(Get-CgFile $c 'memory.max') cpu.max=$(Get-CgFile $c 'cpu.max')" }
      $applied = -not ($lv | Where-Object { $_ -notmatch 'memory\.max=268435456 cpu\.max=50000 100000$' })
      Check 'soak-limits-applied' $applied ($lv -join '; ')
      "t_min,web_cur_mb,work_cur_mb,parent_mb,stats,commit_mb" | Set-Content "$Out\soak-cg.csv"
      $commit0 = Get-CommitMb; $webCur = @(); $wkCur = @()
    }
    $m0 = Get-Runsc
    $memMax = $m0.Ws
    "t_min,ws_mb,private_mb,procs" | Set-Content "$Out\soak-mem.csv"
    "t_min,http,count,count_delta,ps_s,run_s,note" | Set-Content "$Out\soak.csv"
    $start = Get-Date; $end = $start.AddMinutes($SoakMinutes)
    $httpFail = 0; $httpN = 0; $noProgress = 0; $execFail = 0; $minute = 0
    $lastCount = $null; $maxPs = 0.0; $maxRun = 0.0; $slow = @(); $httpErr = @()
    while ($true) {
      $minute++
      $note = @()
      # web
      $httpN++; $code = 0
      try { $code = [int](Invoke-WebRequest -UseBasicParsing -TimeoutSec 15 http://127.0.0.1:18090/).StatusCode } catch { $note += "http: $($_.Exception.Message)" }
      if ($code -ne 200) { $httpFail++; if ($httpErr.Count -lt 5) { $httpErr += "min ${minute}: code $code $($note -join ' ')" } }
      # worker progress
      $e = Time-Cmd { & $podman exec $wk cat /v/count }
      $cnt = $null; $delta = ''
      if ($e.Rc -eq 0 -and $e.Out -match '^\d+$') {
        $cnt = [long]::Parse($e.Out, $ci)
        if ($null -ne $lastCount) { $delta = $cnt - $lastCount; if ($cnt -le $lastCount) { $noProgress++; $note += "count stuck at $cnt" } }
        $lastCount = $cnt
      } else { $execFail++; $note += "exec exit $($e.Rc): $($e.Out)" }
      if ($e.Secs -gt 60) { $slow += "exec ${minute}: $([int]$e.Secs) s" }
      # ps and run timings
      $ps = Time-Cmd { & $podman ps }
      if ($ps.Rc -ne 0) { $note += "ps exit $($ps.Rc)" }
      $maxPs = [math]::Max($maxPs, $ps.Secs)
      if ($ps.Secs -gt 60) { $slow += "ps ${minute}: $([int]$ps.Secs) s" }
      $runS = ''
      if ($minute % 5 -eq 0) {
        $r = Time-Cmd { & $podman run --rm $imgAlpine true }
        $runS = [math]::Round($r.Secs, 2).ToString($ci)
        $maxRun = [math]::Max($maxRun, $r.Secs)
        if ($r.Rc -ne 0) { $note += "run exit $($r.Rc): $($r.Out)" }
        if ($r.Secs -gt 60) { $slow += "run ${minute}: $([int]$r.Secs) s" }
      }
      # cgroup charge of the limited containers; the parent every 5th minute, apart from the timed run above
      if ($lim) {
        $wc = Get-CurMb $web; $kc = Get-CurMb $wk; $webCur += $wc; $wkCur += $kc
        $stats = ((& $podman stats --no-stream --format '{{.Name}} {{.MemUsage}} {{.CPUPerc}}' 2>&1 | Out-String) -split "`r?`n" | Where-Object { $_.Trim() }) -join ' | '
        $par = if ($minute % 5 -eq 0) { (Get-ParentMb).ToString($ci) } else { '' }
        '{0},{1},{2},{3},"{4}",{5}' -f $minute, "$wc", "$kc", $par, ($stats -replace '"', "'"), (Get-CommitMb) | Add-Content "$Out\soak-cg.csv"
      }
      # memory
      $m = Get-Runsc
      $memMax = [math]::Max($memMax, $m.Ws)
      "{0},{1},{2},{3}" -f $minute, $m.Ws.ToString($ci), $m.Priv.ToString($ci), $m.N | Add-Content "$Out\soak-mem.csv"
      '{0},{1},{2},{3},{4},{5},"{6}"' -f $minute, $code, $cnt, $delta, [math]::Round($ps.Secs, 2).ToString($ci), $runS, (($note -join '; ') -replace '"', "'") | Add-Content "$Out\soak.csv"
      if ($minute % 10 -eq 0) { Log "soak minute ${minute}: http $code count $cnt ps $([math]::Round($ps.Secs, 2)) s runsc ws $($m.Ws) MB" }
      $next = $start.AddMinutes($minute)
      if ($next -ge $end) { break }
      $wait = ($next - (Get-Date)).TotalSeconds
      if ($wait -gt 0) { Start-Sleep -Seconds $wait }
    }
    $m1 = Get-Runsc
    # state and logs of the worker
    $states = foreach ($c in $web, $wk) { "$c=" + (& $podman inspect --format '{{.State.Status}}' $c 2>&1 | Out-String).Trim() }
    $logs = & $podman logs $wk 2>&1 | Out-String
    $logs | Set-Content "$Out\soak-work.log"
    $ticks = @([regex]::Matches($logs, '(?m)^TICK \d+ ok')).Count
    $bad = @($logs -split "`n" | Where-Object { $_ -match '^TICK \d+ bad' })
    Check 'soak-http' ($httpFail -eq 0) $(if ($httpFail -eq 0) { "$httpN of $httpN polls returned 200 over $minute min" } else { "$httpFail of $httpN polls failed: $($httpErr -join ' | ')" })
    Check 'soak-work-progress' ($noProgress -eq 0 -and $execFail -eq 0 -and $null -ne $lastCount) "count $lastCount at the end, $noProgress minutes without increase, $execFail failed execs"
    Check 'soak-ticks-ok' ($bad.Count -eq 0 -and $ticks -gt 0) "$ticks ok ticks, $($bad.Count) bad$(if ($bad.Count) { ': ' + (($bad | Select-Object -First 5) -join ' | ') })"
    Check 'soak-exec-latency' ($slow.Count -eq 0) "max podman ps $([math]::Round($maxPs, 2)) s, max podman run --rm $([math]::Round($maxRun, 2)) s$(if ($slow.Count) { '; over 60 s: ' + ($slow -join ', ') })"
    Check 'soak-container-alive' (-not ($states | Where-Object { $_ -notmatch '=running$' })) ($states -join ' ')
    Skip 'soak-memory' "runsc.exe working set start $($m0.Ws) MB, end $($m1.Ws) MB, max $memMax MB; private start $($m0.Priv) MB, end $($m1.Priv) MB"
    if ($lim) {
      # baseline: minutes 3..min(12, n/2); tail: the last min(10, n/4) minutes (at least one each when the run is short)
      $n = $webCur.Count
      $bHi = [math]::Max(1, [math]::Min(12, [int][math]::Floor($n / 2))); $bLo = [math]::Min(3, $bHi)
      $tN = [math]::Max(1, [math]::Min(10, [int][math]::Floor($n / 4)))
      $diffs = @(); $parts = @()
      foreach ($pair in @(@($web, $webCur), @($wk, $wkCur))) {
        $v = @($pair[1])
        if ($v.Count -lt 1) { $parts += "$($pair[0]): no samples"; $diffs += [double]::PositiveInfinity; continue }
        $bm = Get-Mean $v[($bLo - 1)..($bHi - 1)]; $tm = Get-Mean $v[($n - $tN)..($n - 1)]
        if ($null -eq $bm -or $null -eq $tm) { $parts += "$($pair[0]): unreadable"; $diffs += [double]::PositiveInfinity; continue }
        $diffs += $tm - $bm
        $parts += "$($pair[0]) baseline $([math]::Round($bm, 1)) MB (minutes $bLo-$bHi) tail $([math]::Round($tm, 1)) MB (last $tN) +$([math]::Round($tm - $bm, 1)) MB"
      }
      $maxD = ($diffs | Measure-Object -Maximum).Maximum
      Check 'soak-charge-stable' ($maxD -lt 32) "$($parts -join '; '); max growth $([math]::Round($maxD, 1)) MB (want under 32)"
      $oom = foreach ($c in $web, $wk) { "$c running=$((& $podman inspect --format '{{.State.Running}}' $c 2>&1 | Out-String).Trim()) OOMKilled=$((& $podman inspect --format '{{.State.OOMKilled}}' $c 2>&1 | Out-String).Trim())" }
      Check 'soak-no-oom' (-not ($oom | Where-Object { $_ -notmatch 'running=true OOMKilled=false$' })) ($oom -join '; ')
      $thr = foreach ($c in $web, $wk) { "$c " + ((((Get-CgFile $c 'cpu.stat') -split "`r?`n") | Where-Object { $_ -match 'nr_throttled|throttled_usec' } | ForEach-Object { $_ -replace '\s+', '=' }) -join ' ') }
      Skip 'soak-limits-memory' "runsc.exe working set start $($m0.Ws) MB, end $($m1.Ws) MB, max $memMax MB; private start $($m0.Priv) MB, end $($m1.Priv) MB; host commit start $commit0 MB, end $(Get-CommitMb) MB; cpu.stat $($thr -join '; ')"
      # Everything removed: nothing may stay charged to the engine's parent cgroup.
      foreach ($c in $web, $wk) { & $podman rm -f $c *> $null }
      & $podman network rm $net *> $null; & $podman volume rm -f $vol *> $null
      $pc = Get-ParentMb
      Check 'soak-parent-after-rm' ($pc -ge 0 -and $pc -lt 64) "after rm of both containers, network and volume: /libpod_parent memory.current $pc MB (want under 64)"
    }
  } finally {
    foreach ($c in $web, $wk) { & $podman rm -f $c *> $null }
    & $podman network rm $net *> $null; & $podman volume rm -f $vol *> $null
  }
}
