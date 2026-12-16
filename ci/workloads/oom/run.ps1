# Memory exhaustion: does --memory work, and what happens when a container allocates until something gives. The engine must
# survive and the user must be able to tell it was out of memory. Allocator: alloc.py (64 MB chunks, every page touched).
$ci = [Globalization.CultureInfo]::InvariantCulture
$py = 'docker.io/library/python:3.12-slim'; $alp = 'docker.io/library/alpine:3.20'
if ((Pull $py) -and (Pull $alp)) {
  $b64 = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes(((Get-Content -Raw "$WorkloadDir\alloc.py") -replace "`r", '')))
  function Get-Runsc {
    $p = @(Get-Process runsc -ErrorAction SilentlyContinue)
    $ws = ($p | Measure-Object WorkingSet64 -Sum).Sum; $pb = ($p | Measure-Object PrivateMemorySize64 -Sum).Sum
    [pscustomobject]@{ Ws = [math]::Round(([double]$ws) / 1MB, 1); Priv = [math]::Round(([double]$pb) / 1MB, 1) }
  }
  function Get-FreeMb { [math]::Round([double](Get-CimInstance Win32_OperatingSystem).FreePhysicalMemory / 1024, 0) }
  # Runs the allocator detached and polls every 5 s until it stops or $timeout seconds pass; samples memory into $csv.
  function Run-Alloc([string]$name, [int]$capMb, [string[]]$extra, [int]$timeout, [string]$csv) {
    & $podman rm -f $name *> $null
    $runOut = & $podman run -d --name $name --log-driver k8s-file @extra $py sh -c "echo $b64 | base64 -d >/tmp/a.py && exec python -u /tmp/a.py $capMb" 2>&1 | Out-String
    $runRc = $LASTEXITCODE
    $r = [ordered]@{ MinFree = [double]::MaxValue; RunRc = $runRc; RunOut = $runOut.Trim(); Ended = $false; PeakWs = 0.0; PeakPriv = 0.0; EngineLost = $false }
    if ($runRc -ne 0) { return [pscustomobject]$r }
    if ($csv) { 't_s,runsc_ws_mb,runsc_priv_mb,host_free_mb,last_alloc' | Set-Content $csv }
    $sw = [Diagnostics.Stopwatch]::StartNew(); $fails = 0
    while ($sw.Elapsed.TotalSeconds -lt $timeout) {
      $m = Get-Runsc
      $r.PeakWs = [math]::Max($r.PeakWs, $m.Ws); $r.PeakPriv = [math]::Max($r.PeakPriv, $m.Priv)
      $free = Get-FreeMb; $r.MinFree = [math]::Min($r.MinFree, $free)
      $st = (& $podman inspect --format '{{.State.Status}}' $name 2>&1 | Out-String).Trim()
      if ($LASTEXITCODE -ne 0) { $fails++; if ($fails -ge 6) { $r.EngineLost = $true; break } } else { $fails = 0 }
      if ($csv) {
        $last = (& $podman logs --tail 1 $name 2>&1 | Out-String).Trim()
        '{0},{1},{2},{3},"{4}"' -f [int]$sw.Elapsed.TotalSeconds, $m.Ws.ToString($ci), $m.Priv.ToString($ci), $free, ($last -replace '"', "'") | Add-Content $csv
      }
      if ($st -in 'exited', 'stopped', 'dead') { $r.Ended = $true; break }
      Start-Sleep 5
    }
    $r.Secs = [int]$sw.Elapsed.TotalSeconds
    $r.Logs = & $podman logs $name 2>&1 | Out-String
    $r.Exit = (& $podman inspect --format '{{.State.ExitCode}}' $name 2>&1 | Out-String).Trim()
    $r.Oom = (& $podman inspect --format '{{.State.OOMKilled}}' $name 2>&1 | Out-String).Trim()
    $r.Err = (& $podman inspect --format '{{.State.Error}}' $name 2>&1 | Out-String).Trim()
    $r.HostMem = (& $podman inspect --format '{{.HostConfig.Memory}}' $name 2>&1 | Out-String).Trim()
    $allocs = [regex]::Matches($r.Logs, 'ALLOC (\d+)') | ForEach-Object { [int]$_.Groups[1].Value }
    $r.PeakMb = if ($allocs) { ($allocs | Measure-Object -Maximum).Maximum } else { 0 }
    [pscustomobject]$r
  }

  # --- what the guest thinks it has
  $mi = (& $podman run --rm $alp sh -c 'grep -E "^(MemTotal|MemAvailable)" /proc/meminfo' 2>&1 | Out-String) -replace '\s+', ' '
  # MemTotal is the host's physical memory, as runsc reports it on Linux (node sentry-meminfo-windows: it was a fixed 2 GB).
  $phys = [double](Get-CimInstance Win32_ComputerSystem).TotalPhysicalMemory
  $gt = if ($mi -match 'MemTotal: (\d+) kB') { [double]$Matches[1] * 1KB } else { -1 }
  Check 'guest-meminfo' ($gt -gt 0 -and [math]::Abs($gt - $phys) -le 0.05 * $phys) "$($mi.Trim()); host physical memory $([math]::Round($phys / 1MB)) MB (MemTotal within 5 % expected)"
  Skip 'host-memory' "host free $(Get-FreeMb) MB at start, runsc working set $((Get-Runsc).Ws) MB"

  # --- (a) --memory 256m
  try {
    $a = Run-Alloc 'wl-oom-a' 1024 @('--memory', '256m') 180 ''
    Check 'memory-limit-accepted' ($a.RunRc -eq 0) "podman run --memory 256m exit $($a.RunRc) $($a.RunOut) HostConfig.Memory=$($a.HostMem)"
    if ($a.RunRc -eq 0) {
      $killed = $a.Exit -eq '137' -and $a.Oom -eq 'true' -and $a.PeakMb -lt 400
      $why = "peak ALLOC $($a.PeakMb) MB, exit $($a.Exit), OOMKilled $($a.Oom), ended $($a.Ended) after $($a.Secs) s"
      if (-not $killed) { $why += '; want exit 137 and OOMKilled true below 400 MB (gvisor-windows ADR 0038)' }
      Check 'memory-limit-enforced' $killed $why
    }
    $a.Logs | Set-Content "$Out\oom-a.log"
  } finally { & $podman rm -f 'wl-oom-a' *> $null }

  # --- (b) no limit, cap 11 GB
  $startUp = $true
  try {
    $b = Run-Alloc 'wl-oom-b' 11264 @() 1200 "$Out\oom-mem.csv"
    $b.Logs | Set-Content "$Out\oom-b.log"
    $tail = ($b.Logs -split "`n" | Where-Object { $_.Trim() } | Select-Object -Last 3) -join ' / '
    $how = if ($b.RunRc -ne 0) { "start failed: $($b.RunOut)" }
      elseif ($b.EngineLost) { 'engine stopped answering during the run' }
      elseif (-not $b.Ended) { "still running after $($b.Secs) s" }
      elseif ($b.Logs -match 'CAPREACHED') { 'cap of 11 GB reached' }
      elseif ($b.Logs -match 'MEMORYERROR') { 'MemoryError in python' }
      elseif ($b.Oom -eq 'true') { 'killed, OOMKilled' }
      else { "ended without MemoryError" }
    $detail = "$how; peak ALLOC $($b.PeakMb) MB, exit $($b.Exit), OOMKilled $($b.Oom), error [$($b.Err)], after $($b.Secs) s; log tail: $tail"
    Check 'oom-unlimited-ends' ($b.RunRc -eq 0 -and $b.Ended) $detail
    Skip 'oom-peak' "peak allocated $($b.PeakMb) MB, peak runsc working set $($b.PeakWs) MB, private $($b.PeakPriv) MB, lowest host free memory $($b.MinFree) MB (the allocation is real host memory even when runsc.exe's own counters stay small)"
    $up = Wait-Until 120 { & $podman info *> $null; $LASTEXITCODE -eq 0 }
    Check 'engine-survives-oom' $up "podman info $(if ($up) { 'answers' } else { 'did not answer within 120 s' })"
    $o = (& $podman run --rm $alp echo ok 2>&1 | Out-String).Trim()
    Check 'engine-works-after-oom' ($o -eq 'ok') "podman run --rm alpine echo ok -> [$o]"
    if ($b.Logs -match 'CAPREACHED' -and $b.Exit -eq '0') { Skip 'oom-reported' "never ran out of memory: the 11 GB cap was reached with exit 0 (runner has 16 GB)" }
    else {
      $rep = ($b.Exit -ne '0' -and $b.Exit -ne '') -or $b.Oom -eq 'true' -or $b.Logs -match 'MemoryError|MEMORYERROR'
      Check 'oom-reported' $rep "exit $($b.Exit), OOMKilled $($b.Oom), MemoryError in output: $($b.Logs -match 'MEMORYERROR')"
    }
  } finally { & $podman rm -f 'wl-oom-b' *> $null }
  # The other limits of gvisor-windows ADR 0038 (memory accounting, pids, cpu, blkio).
  . "$WorkloadDir\limits.ps1"
}
