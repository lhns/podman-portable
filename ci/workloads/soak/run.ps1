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
  $b64 = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes(((Get-Content -Raw "$WorkloadDir\work.sh") -replace "`r", '')))
  $imgAlpine = 'docker.io/library/alpine:3.20'
  try {
    foreach ($c in $web, $wk) { & $podman rm -f $c *> $null }
    & $podman network rm $net *> $null; & $podman volume rm -f $vol *> $null
    & $podman network create $net *> $null
    & $podman volume create $vol *> $null
    $o = & $podman run -d --name $web --network $net -p 127.0.0.1:18090:80 docker.io/library/nginx:alpine 2>&1 | Out-String
    Check 'soak-start-web' ($LASTEXITCODE -eq 0) $o.Trim()
    $o = & $podman run -d --name $wk --network $net -v "${vol}:/v" --log-driver k8s-file $imgAlpine sh -c "echo $b64 | base64 -d >/tmp/w.sh && sh /tmp/w.sh" 2>&1 | Out-String
    Check 'soak-start-work' ($LASTEXITCODE -eq 0) $o.Trim()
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
  } finally {
    foreach ($c in $web, $wk) { & $podman rm -f $c *> $null }
    & $podman network rm $net *> $null; & $podman volume rm -f $vol *> $null
  }
}
