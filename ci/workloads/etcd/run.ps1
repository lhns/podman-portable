# etcd (Go, distroless: no shell, so the binary runs with explicit args): put/get, `etcdctl check perf`, WAL fsync latency from /metrics.
# Gating: the checks that passed in all three Windows modes in two runs (docs/workloads-hard-apps.md).
$Gated = @('etcd-put-get', 'etcd-wal-fsync', 'etcd-clean-stop')
$img = 'gcr.io/etcd-development/etcd:v3.5.36@sha256:134632eca07999d6e642a3ef115ccc253c34d9d93be04f85be074f72aa8ac406'
$ctr = 'wl-etcd'
function Log-Tail([string]$name) { ((& $podman logs --tail 3 $name 2>&1 | Out-String).Trim() -replace '\s*[\r\n]+\s*', ' / ') }
function Stop-Clean([string]$name, [string]$check, [int]$sec = 20) {
  $t = Get-Date
  & $podman stop -t $sec $name *> $null
  $rc = $LASTEXITCODE; $secs = [int]((Get-Date) - $t).TotalSeconds; $st = Ctr-State $name
  Result $check ($rc -eq 0 -and $secs -lt $sec) "stop exit $rc in $secs s (kill after $sec s); then $st"
}
if (Pull $img) {
  try {
    & $podman rm -f $ctr *> $null
    $o = & $podman run -d --name $ctr -p 127.0.0.1:18180:2379 $img /usr/local/bin/etcd --name wl --data-dir /etcd-data `
      --listen-client-urls http://0.0.0.0:2379 --advertise-client-urls http://127.0.0.1:2379 2>&1 | Out-String
    $rc = $LASTEXITCODE
    $t = Get-Date; $box = @{ out = '' }
    $up = $rc -eq 0 -and (Wait-Until 60 { $box.out = (& $podman exec $ctr etcdctl endpoint health 2>&1 | Out-String).Trim(); $LASTEXITCODE -eq 0 })
    $secs = [int]((Get-Date) - $t).TotalSeconds
    $put = (& $podman exec $ctr etcdctl put wlk wlv 2>&1 | Out-String).Trim(); $prc = $LASTEXITCODE
    $get = (& $podman exec $ctr etcdctl get wlk --print-value-only 2>&1 | Out-String).Trim(); $grc = $LASTEXITCODE
    $st = Ctr-State $ctr
    $ok = $up -and $prc -eq 0 -and $grc -eq 0 -and $put -eq 'OK' -and $get -eq 'wlv'
    Result 'etcd-put-get' $ok "$(if ($rc -eq 0) { "health after $secs s [$($box.out)]; put [$put] exit $prc; get [$get] exit $grc (expected wlv)" } else { "run failed rc ${rc}: $($o.Trim())" }); container $st [$(Log-Tail $ctr)]"
    if ($up) {
      # Info: etcd's own load test (it prints PASS/FAIL lines per criterion) and the WAL fsync latency of this disk
      $p = Invoke-Timed 120 @('exec', $ctr, 'etcdctl', 'check', 'perf', '--load=s')
      $lines = ($p.Out -split '\r?\n' | Where-Object { $_ -match 'PASS|FAIL|Slowest|Stddev|throughput' } | ForEach-Object { $_.Trim() } | Select-Object -First 8) -join ' / '
      # A reading of the host disk's flush latency, not a pass/fail of the engine (its 1 s slowest-request bound fails on runners).
      Result 'etcd-check-perf' $true "etcdctl verdict $(if ($p.Rc -eq 0) { 'PASS' } else { 'FAIL' }), exit $($p.Rc) in $($p.Secs) s: [$(if ($lines) { $lines } else { $p.Out.Substring([math]::Max(0, $p.Out.Length - 300)) })]"
      $m = Get-Http 'http://127.0.0.1:18180/metrics' 30 'etcd_disk_wal_fsync_duration_seconds_sum'
      $sum = [regex]::Match($m.Body, '(?m)^etcd_disk_wal_fsync_duration_seconds_sum\s+(\S+)')
      $cnt = [regex]::Match($m.Body, '(?m)^etcd_disk_wal_fsync_duration_seconds_count\s+(\S+)')
      if ($sum.Success -and $cnt.Success -and [double]::Parse($cnt.Groups[1].Value, [cultureinfo]::InvariantCulture) -gt 0) {
        $ms = [double]::Parse($sum.Groups[1].Value, [cultureinfo]::InvariantCulture) / [double]::Parse($cnt.Groups[1].Value, [cultureinfo]::InvariantCulture) * 1000
        Result 'etcd-wal-fsync' $true "mean $([math]::Round($ms, 3)) ms over $($cnt.Groups[1].Value) fsyncs (sum $($sum.Groups[1].Value) s)"
      } else {
        Result 'etcd-wal-fsync' $false "metrics HTTP $($m.Code) after $($m.Secs) s, no fsync histogram: [$($m.Body.Substring(0, [math]::Min(120, $m.Body.Length)))]"
      }
    }
    Stop-Clean $ctr 'etcd-clean-stop' 20
  } finally {
    & $podman rm -f $ctr *> $null
    Remove-Images @($img)
  }
}
