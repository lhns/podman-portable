# ClickHouse (C++ with runtime-compiled/vectorized code paths): MergeTree table, 100000 rows inserted, count and sum compared.
$Gated = @()
$img = 'docker.io/clickhouse/clickhouse-server:24.8.14.39@sha256:1ffa82edee000a42c09313bd9f1293d94c570aee74babc1b3ca9983a35fa597b'
$ctr = 'wl-clickhouse'
function Log-Tail([string]$name) { ((& $podman logs --tail 3 $name 2>&1 | Out-String).Trim() -replace '\s*[\r\n]+\s*', ' / ') }
function Stop-Clean([string]$name, [string]$check, [int]$sec = 20) {
  $t = Get-Date
  & $podman stop -t $sec $name *> $null
  $rc = $LASTEXITCODE; $secs = [int]((Get-Date) - $t).TotalSeconds; $st = Ctr-State $name
  Result $check ($rc -eq 0 -and $secs -lt $sec) "stop exit $rc in $secs s (kill after $sec s); then $st"
}
# Ch <query>: clickhouse-client -q in the container; Rc and Out of the call (the query has no quotes, so it goes as one argument)
function Ch([string]$q) {
  $o = & $podman exec $ctr clickhouse-client -q $q 2>&1 | Out-String
  [pscustomobject]@{ Rc = $LASTEXITCODE; Out = $o.Trim() }
}
if (Pull $img) {
  try {
    & $podman rm -f $ctr *> $null
    $o = & $podman run -d --name $ctr --ulimit nofile=262144:262144 $img 2>&1 | Out-String
    $rc = $LASTEXITCODE
    $t = Get-Date; $box = @{ out = '' }
    $up = $rc -eq 0 -and (Wait-Until 180 { $c = Ch 'SELECT 1'; $box.out = $c.Out; $c.Rc -eq 0 -and $c.Out -eq '1' })
    $secs = [int]((Get-Date) - $t).TotalSeconds
    $st = Ctr-State $ctr
    Result 'clickhouse-select-1' $up "$(if ($rc -eq 0) { "after $secs s: [$($box.out)]" } else { "run failed rc ${rc}: $($o.Trim())" }); container $st [$(Log-Tail $ctr)]"
    if ($up) {
      $steps = @(
        @('create', 'CREATE TABLE wl (n UInt64) ENGINE = MergeTree ORDER BY n'),
        @('insert', 'INSERT INTO wl SELECT number FROM numbers(100000)'),
        @('select', 'SELECT count(), sum(n) FROM wl'))
      $failed = ''; $res = $null
      foreach ($s in $steps) {
        $res = Ch $s[1]
        if ($res.Rc -ne 0) { $failed = "step $($s[0]) exit $($res.Rc): $($res.Out)"; break }
      }
      # count 100000, sum 0+...+99999 = 4999950000 (tab separated)
      $ok = -not $failed -and $res.Out -match '^100000\s+4999950000$'
      Result 'clickhouse-mergetree' $ok "$(if ($failed) { $failed } else { "select returned [$($res.Out)], expected 100000 4999950000" }); container $(Ctr-State $ctr) [$(Log-Tail $ctr)]"
    }
    Stop-Clean $ctr 'clickhouse-clean-stop' 30
  } finally {
    & $podman rm -f $ctr *> $null
    Remove-Images @($img)
  }
}
