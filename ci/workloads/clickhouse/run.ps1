# ClickHouse (C++ with runtime-compiled/vectorized code paths): MergeTree table, 100000 rows inserted, count and sum compared.
# The server runs twice: as the image starts it (the clickhouse-* checks), and with ptrace refused by a seccomp profile
# (clickhouse-noptrace-*). The server hashes its loaded code at start; on a mismatch with the hash stored in the binary it
# calls ptrace(PTRACE_TRACEME) and exits with code 246 unless that fails (a debugger's breakpoints). On Windows the
# loaded code holds the engine's syscall patches (gvisor-windows node platform-guest-reads-patched-code), and since
# gvisor-windows ADR 0060 PTRACE_TRACEME succeeds. The first row shows that defect; the second keeps the start
# measurable. (skip_binary_checksum_checks does not stop the exit in 24.8: run 49708194709.) The profile is docs/seccomp-noptrace.json.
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
# The last lines of the server's error log (podman cp works whether the server still runs or not).
function Err-Tail {
  $f = Join-Path $Out "ctr-$ctr-err.log"
  & $podman cp "${ctr}:/var/log/clickhouse-server/clickhouse-server.err.log" $f *> $null
  if (Test-Path $f) { ((Get-Content $f -Tail 40 | Select-String -Pattern '<Error>|Code: \d+' | Select-Object -Last 1).Line -replace '^(.{0,300}).*$', '$1') } else { '' }
}
# Server <prefix> <run args...>: the server started, SELECT 1 within 300 s, the MergeTree steps, a clean stop.
function Server([string]$p, [string[]]$runArgs) {
  # A container of its own per row: a server stuck as running (gw:runsc-container-running-after-exit) blocks only its row.
  $script:ctr = "wl-$p"
  & $podman rm -f $ctr *> $null
  $o = & $podman run -d --name $ctr --ulimit nofile=262144:262144 @runArgs 2>&1 | Out-String
  $rc = $LASTEXITCODE
  $t = Get-Date; $box = @{ out = '' }
  # 600 s: with the patched-text cache wiped at each exec of the 510 MB binary the start took 155 to 313 s (workloads 49842229390).
  $up = $rc -eq 0 -and (Wait-Until 600 { $c = Ch 'SELECT 1'; $box.out = $c.Out; $c.Rc -eq 0 -and $c.Out -eq '1' })
  $secs = [int]((Get-Date) - $t).TotalSeconds
  $more = ''
  if ($rc -eq 0 -and -not $up) {
    # Slow or stuck: the processes' CPU time, twice 10 s apart (rising = working, flat = stuck), and the server's error.
    $p1 = (& $podman exec $ctr ps -eo pid,stat,time,args 2>&1 | Out-String).Trim(); Start-Sleep 10
    $p2 = (& $podman exec $ctr ps -eo pid,stat,time,args 2>&1 | Out-String).Trim()
    $more = "; ps: [$($p1 -replace '\s*[\r\n]+\s*', ' / ')] 10 s later: [$($p2 -replace '\s*[\r\n]+\s*', ' / ')]; err log: [$(Err-Tail)]"
  }
  $st = Ctr-State $ctr
  # Known on Windows: the server hashes its loaded code, which holds the engine's patches, and exits with code 246.
  $known = if ($p -eq 'clickhouse' -and $Mode -notin 'linux', 'stock' -and -not $up) { 'known: gw:platform-guest-reads-patched-code (workaround: docs/limits.md); ' } else { '' }
  Result "$p-select-1" $up "$known$(if ($rc -eq 0) { "after $secs s: [$($box.out)]" } else { "run failed rc ${rc}: $($o.Trim())" }); container $st [$(Log-Tail $ctr)]$more"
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
    Result "$p-mergetree" $ok "$(if ($failed) { $failed } else { "select returned [$($res.Out)], expected 100000 4999950000" }); container $(Ctr-State $ctr) [$(Log-Tail $ctr)]"
  }
  Stop-Clean $ctr "$p-clean-stop" 30
  & $podman rm -f $ctr *> $null
}
if (Pull $img) {
  try {
    # The binary alone first (a one-shot query, no server): slow or stuck at start shows here (round 1: server start took
    # 133 s natively, and printed nothing in 200 s in the rewrite modes). A hang here skips the server part.
    & $podman rm -f wl-ch-local *> $null
    $l = Invoke-Timed 300 @('run', '--rm', '--name', 'wl-ch-local', '--entrypoint', 'clickhouse', $img, 'local', '--query', 'SELECT 1')
    & $podman rm -f wl-ch-local *> $null
    Result 'clickhouse-local-select-1' ($l.Rc -eq 0 -and $l.Out -match '(?m)^1$') "clickhouse local: exit $($l.Rc) in $($l.Secs) s: [$($l.Out.Substring([math]::Max(0, $l.Out.Length - 200)))]"
    if ($l.Rc -eq 124) { Result 'clickhouse-select-1' $false 'skipped: clickhouse local hung' }
    else {
      Server 'clickhouse' @($img)
      # The profile of docs/limits.md (Podman's default with ptrace refused), copied into the share: the engine opens it.
      $sc = Join-Path $Share 'seccomp-noptrace.json'
      # (the Linux jobs run a copy of ci/workloads alone: the checkout's docs folder then)
      $doc = [IO.Path]::Combine($PSScriptRoot, '..', '..', '..', 'docs', 'seccomp-noptrace.json')
      if (-not (Test-Path $doc) -and $env:GITHUB_WORKSPACE) { $doc = [IO.Path]::Combine($env:GITHUB_WORKSPACE, 'docs', 'seccomp-noptrace.json') }
      Copy-Item $doc $sc -Force
      Server 'clickhouse-noptrace' @('--security-opt', "seccomp=$sc", $img)
    }
  } finally {
    & $podman rm -f wl-clickhouse wl-clickhouse-noptrace *> $null
    Remove-Images @($img)
  }
}
