# App + postgres + redis with docker compose (the launcher's docker.exe): healthchecks, service-name DNS, published port,
# named volume, and the stack after an engine restart.
$f = "$WorkloadDir\compose.yaml"
$env:APP_B64 = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes(((Get-Content -Raw "$WorkloadDir\app.py") -replace "`r", '')))
$imgs = 'docker.io/library/alpine:3.20', 'docker.io/library/postgres:16', 'docker.io/library/redis:7', 'docker.io/library/python:3.12-slim'
$pulled = $true
foreach ($i in $imgs) { if (-not (Pull $i)) { $pulled = $false } }
if ($pulled) {
  # --- do healthchecks run at all? (Podman schedules them with systemd timers; the engine has none)
  $hc = 'wl-hc'
  try {
    & $podman rm -f $hc *> $null
    & $podman run -d --name $hc --health-cmd 'true' --health-interval 2s $imgs[0] sleep 300 *> $null
    $box = @{ st = 'unknown' }
    $ran = Wait-Until 60 { $box.st = (& $podman inspect --format '{{.State.Health.Status}}' $hc 2>&1 | Out-String).Trim(); $box.st -eq 'healthy' }
    $st = $box.st
    Check 'healthcheck-runs' $ran "status after $(if ($ran) { 'wait' } else { '60 s' }): $st"
    if (-not $ran) {
      $m = (& $podman healthcheck run $hc 2>&1 | Out-String).Trim()
      $mrc = $LASTEXITCODE
      $st2 = (& $podman inspect --format '{{.State.Health.Status}}' $hc 2>&1 | Out-String).Trim()
      Skip 'healthcheck-run-manually' "podman healthcheck run exit $mrc ($m), status then: $st2"
    }
  } finally { & $podman rm -f $hc *> $null }

  # compose up --wait in a job with a hard timeout; the output goes to $Out\compose-up-<tag>.log
  function Compose-Up([string]$tag, [bool]$manualHealth = $false) {
    $t = Get-Date
    $j = Start-Job { param($d, $f) & $d compose -f $f -p wl up -d --wait --wait-timeout 180 2>&1 | Out-String } -ArgumentList $docker, $f
    $h = $null
    if ($manualHealth) {
      # Stand-in for the missing timers: run the healthchecks by hand while compose waits.
      $h = Start-Job { param($p) for ($i = 0; $i -lt 120; $i++) { foreach ($c in 'wl-postgres-1', 'wl-redis-1') { & $p healthcheck run $c *> $null }; Start-Sleep 2 } } -ArgumentList $podman
    }
    $done = Wait-Job $j -Timeout 240
    $out = if ($done) { Receive-Job $j } else { Stop-Job $j; 'TIMEOUT after 240 s' }
    Remove-Job $j -Force
    if ($h) { Stop-Job $h; Remove-Job $h -Force }
    $secs = [int]((Get-Date) - $t).TotalSeconds
    "$out" | Set-Content "$Out\compose-up-$tag.log"
    $ps = & $docker compose -f $f -p wl ps --format '{{.Name}}={{.Status}}' 2>&1 | Out-String
    [pscustomobject]@{ Ok = [bool]($done -and $out -notmatch 'unhealthy|Error|error' -and $out -match 'Healthy|Started'); Secs = $secs; Out = "$out".Trim(); Ps = ($ps.Trim() -replace '\s*[\r\n]+', '; ') }
  }
  function Get-App { # the JSON of GET / from Windows, retried for 30 s
    $box = @{ r = '' }
    Wait-Until 30 { try { $box.r = (Invoke-WebRequest -UseBasicParsing -TimeoutSec 5 http://127.0.0.1:18081/).Content; $true } catch { $box.r = "$_"; $false } } | Out-Null
    $box.r
  }
  try {
    $r = Compose-Up 'first'
    Log "compose up: ok=$($r.Ok) in $($r.Secs) s"
    $manual = $false
    if (-not $r.Ok) {
      Check 'stack-healthy' $false "after $($r.Secs) s: $(($r.Out -split "`n" | Select-Object -Last 4) -join ' / ') ps: $($r.Ps)"
      & $docker compose -f $f -p wl down *> $null
      # Second attempt with healthchecks run by hand: tells whether only the scheduling is missing.
      $r = Compose-Up 'manual-health' $true
      $manual = $true
      Skip 'stack-healthy-with-manual-healthchecks' "ok=$($r.Ok) after $($r.Secs) s: ps: $($r.Ps)"
    } else { Check 'stack-healthy' $true "up --wait in $($r.Secs) s: $($r.Ps)" }
    if ($r.Ok) {
      $a = Get-App
      Check 'app-answers' ($a -match '"pg": ?"ok"' -and $a -match '"redis": ?"ok"') "GET / -> $a"
      $o = & $docker compose -f $f -p wl exec -T postgres psql -U postgres -v ON_ERROR_STOP=1 -c 'create table wl(v text); insert into wl values (''before-restart'')' 2>&1 | Out-String
      Check 'data-write' ($LASTEXITCODE -eq 0) "exit $LASTEXITCODE $($o.Trim())"
      $up = Restart-Engine
      Log "engine restarted: $up"
      if ($up) {
        $r2 = Compose-Up 'after-restart' $manual
        Check 'stack-back-after-engine-restart' $r2.Ok "up --wait in $($r2.Secs) s: $(if ($r2.Ok) { $r2.Ps } else { ($r2.Out -split "`n" | Select-Object -Last 4) -join ' / ' })"
        if ($r2.Ok) {
          $v = (& $docker compose -f $f -p wl exec -T postgres psql -U postgres -tA -c 'select v from wl' 2>&1 | Out-String).Trim()
          Check 'data-survives-engine-restart' ($v -eq 'before-restart') "row: [$v]"
          $a = Get-App
          Check 'app-answers-after-restart' ($a -match '"pg": ?"ok"' -and $a -match '"redis": ?"ok"') "GET / -> $a"
        }
      } else { Check 'engine-restart' $false 'engine did not answer within 120 s' }
    }
  } finally {
    & $docker compose -f $f -p wl logs --no-color --tail 40 2>&1 | Set-Content "$Out\compose-logs.txt"
    & $docker compose -f $f -p wl down -v *> $null
  }
}
