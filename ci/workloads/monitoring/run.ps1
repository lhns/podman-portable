# Prometheus (Go, TSDB with mmap) scraping itself, and Grafana (Go + SQLite): the scrape shows up, the health endpoint says database ok.
# Gating: the checks that passed in all three Windows modes in two runs (docs/workloads-hard-apps.md).
$Gated = @('monitoring-prometheus-up', 'monitoring-grafana-health', 'monitoring-prometheus-clean-stop', 'monitoring-grafana-clean-stop')
$promImg = 'docker.io/prom/prometheus:v3.16.0@sha256:e04987641b57704f408e31f6373ba4138ecf27cb4a165d24aabb6c38fddd0f06'
$grafImg = 'docker.io/grafana/grafana:11.6.16@sha256:d67af92050b8d93b393dc741864752a69c9da1ffa39c1bb9af49ad5d9e47d2c3'
$prom = 'wl-prometheus'; $graf = 'wl-grafana'
function Log-Tail([string]$name) { ((& $podman logs --tail 3 $name 2>&1 | Out-String).Trim() -replace '\s*[\r\n]+\s*', ' / ') }
function Stop-Clean([string]$name, [string]$check, [int]$sec = 20) {
  $t = Get-Date
  & $podman stop -t $sec $name *> $null
  $rc = $LASTEXITCODE; $secs = [int]((Get-Date) - $t).TotalSeconds; $st = Ctr-State $name
  Result $check ($rc -eq 0 -and $secs -lt $sec) "stop exit $rc in $secs s (kill after $sec s); then $st"
}
$p1 = Pull $promImg; $p2 = Pull $grafImg
try {
  & $podman rm -f $prom $graf *> $null
  $up1 = $false; $up2 = $false
  if ($p1) {
    $o = & $podman run -d --name $prom -p 127.0.0.1:18190:9090 $promImg 2>&1 | Out-String
    $rc = $LASTEXITCODE
  }
  if ($p2) {
    $o2 = & $podman run -d --name $graf -p 127.0.0.1:18191:3000 $grafImg 2>&1 | Out-String
    $rc2 = $LASTEXITCODE
  }
  if ($p1) {
    # A scrape of itself needs the 15 s default interval; the result of `up` for job prometheus must be "1".
    $t = Get-Date; $box = @{ v = '' }
    $up1 = $rc -eq 0 -and (Wait-Until 150 {
        try {
          $q = Invoke-RestMethod -TimeoutSec 10 'http://127.0.0.1:18190/api/v1/query?query=up'
          $hit = @($q.data.result | Where-Object { $_.metric.job -eq 'prometheus' }) | Select-Object -First 1
          $box.v = if ($hit) { "up=$($hit.value[1])" } else { "no series yet (status $($q.status))" }
          $hit -and $hit.value[1] -eq '1'
        } catch { $box.v = "$_"; $false }
      })
    $secs = [int]((Get-Date) - $t).TotalSeconds
    $st = Ctr-State $prom
    Result 'monitoring-prometheus-up' $up1 "$(if ($rc -eq 0) { "after $secs s: [$($box.v)]" } else { "run failed rc ${rc}: $($o.Trim())" }); container $st [$(Log-Tail $prom)]"
  }
  if ($p2) {
    $g = if ($rc2 -eq 0) { Get-Http 'http://127.0.0.1:18191/api/health' 180 '"database":\s*"ok"' } else { $null }
    $st = Ctr-State $graf
    Result 'monitoring-grafana-health' ($g -and $g.Ok) "$(if ($g) { "HTTP $($g.Code) after $($g.Secs) s: [$(($g.Body -replace '\s+', ' '))]" } else { "run failed rc ${rc2}: $($o2.Trim())" }); container $st [$(Log-Tail $graf)]"
  }
  if ($p1) { Stop-Clean $prom 'monitoring-prometheus-clean-stop' 20 }
  if ($p2) { Stop-Clean $graf 'monitoring-grafana-clean-stop' 20 }
} finally {
  & $podman rm -f $prom $graf *> $null
  Remove-Images @($promImg, $grafImg)
}
