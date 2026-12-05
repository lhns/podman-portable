# App check on Windows: Java, postgres (restart, engine restart, SELECT 1 over the published port) and nginx through the launcher's podman. Prints a timing
# line per step ("APP TIME <step> <s> s") and "APP FAIL <what>" per failure; the exit code is 1 on any failure.
# Linux twin: ci/app-check.sh.
param([Parameter(Mandatory)][string]$Podman, [string]$EngineCtl = '', [string]$AppsDir = "$PSScriptRoot\..\tests\apps")
$ErrorActionPreference = 'Continue'
$PG = 'docker.io/library/postgres:16'
$script:failed = $false
function Fail($m) { "APP FAIL $m"; $script:failed = $true }
$script:t0 = Get-Date
function Start-Phase($n) { "APP BEGIN $n"; $script:t0 = Get-Date }
function Stop-Phase($n) { "APP TIME $n $([int]((Get-Date) - $script:t0).TotalSeconds) s" }
function Diag($c) {
  "APP diag ${c}: $(& $Podman inspect -f 'status={{.State.Status}} exit={{.State.ExitCode}} error={{.State.Error}} oom={{.State.OOMKilled}}' $c 2>&1)"
  & $Podman logs $c 2>&1 | Select-Object -Last 40
}
function Pg-Diag { # why postgres did not start: log config, then the same command in the foreground, with the volume and without
  "APP diag logconfig: $(& $Podman inspect pg -f '{{.HostConfig.LogConfig.Type}} {{.HostConfig.LogConfig.Path}} {{.State.Error}}' 2>&1)"
  foreach ($v in @(@('with the volume', @('-e', 'PGDATA=/v/pg', '-v', 'pgvol:/v')), @('without the volume (default PGDATA)', @()))) {
    "APP diag foreground $($v[0]):"
    $j = Start-Job { param($p, $img, $a) & $p run --rm --name pgdiag -e POSTGRES_PASSWORD=pw @a $img 2>&1 } -ArgumentList $Podman, $PG, $v[1]
    Start-Sleep 45
    & $Podman rm -f pgdiag *> $null
    Wait-Job $j -Timeout 20 | Out-Null
    Receive-Job $j 2>&1 | Select-Object -First 60
    Remove-Job $j -Force
  }
}
$IMG = 'mirror.gcr.io/library/alpine:3.20'
$HcBurst = @(1..16 | ForEach-Object { "hcb$_" })
$HcRestart = @(1..4 | ForEach-Object { "hcr$_" })
function Cleanup { & $Podman rm -f pg web pgdiag hc hcbad @HcBurst @HcRestart *> $null; & $Podman volume rm -f pgvol *> $null }
function Wait-Ready($c, $sec) { # pg_isready over TCP (the init server of the image listens on its socket only)
  $d = (Get-Date).AddSeconds($sec)
  while ((Get-Date) -lt $d) {
    & $Podman exec $c pg_isready -U postgres -h 127.0.0.1 -q *> $null
    if ($LASTEXITCODE -eq 0) { return $true }
    if ((& $Podman inspect -f '{{.State.Running}}' $c 2>$null) -ne 'true') { return $false }  # exited: no point waiting
    Start-Sleep 2
  }
  $false
}
function Read-Exact($s, [int]$n) {
  $buf = [byte[]]::new($n); $off = 0
  while ($off -lt $n) {
    $r = $s.Read($buf, $off, $n - $off)
    if ($r -le 0) { throw 'connection closed' }
    $off += $r
  }
  return , $buf
}
function Read-PgMsg($s) { # one backend message: type byte, int32 length (counting itself), body
  $h = Read-Exact $s 5
  $len = ([int]$h[1] -shl 24) -bor ([int]$h[2] -shl 16) -bor ([int]$h[3] -shl 8) -bor [int]$h[4]
  $body = if ($len -gt 4) { Read-Exact $s ($len - 4) } else { , [byte[]]@() }
  [pscustomobject]@{ Type = [char]$h[0]; Body = $body }
}
function Invoke-PgSelect1($s) { # startup (user postgres, trust auth), then the simple query SELECT 1; $null when fine, else why not
  $p = [Text.Encoding]::ASCII.GetBytes("user`0postgres`0database`0postgres`0`0")
  $n = 8 + $p.Length
  $s.Write([byte[]](($n -shr 24), (($n -shr 16) -band 255), (($n -shr 8) -band 255), ($n -band 255), 0, 3, 0, 0) + $p, 0, $n)
  while ($true) {
    $m = Read-PgMsg $s
    if ($m.Type -ceq 'E') { return "startup error: $([Text.Encoding]::ASCII.GetString($m.Body))" }
    if ($m.Type -ceq 'R' -and ($m.Body[0] -ne 0 -or $m.Body[1] -ne 0 -or $m.Body[2] -ne 0 -or $m.Body[3] -ne 0)) { return "server asks for authentication $($m.Body[3]), trust expected" }
    if ($m.Type -ceq 'Z') { break }  # ReadyForQuery
  }
  $q = [byte[]](81, 0, 0, 0, 13) + [Text.Encoding]::ASCII.GetBytes("SELECT 1`0")
  $s.Write($q, 0, $q.Length)
  $got = $null
  while ($true) {
    $m = Read-PgMsg $s
    if ($m.Type -ceq 'E') { return "query error: $([Text.Encoding]::ASCII.GetString($m.Body))" }
    if ($m.Type -ceq 'D') {  # DataRow: int16 columns, then per column int32 length and the text
      $got = if ($m.Body.Length -ge 6) { [Text.Encoding]::ASCII.GetString($m.Body, 6, $m.Body.Length - 6) } else { '' }
    }
    if ($m.Type -ceq 'Z') { break }
  }
  $s.Write([byte[]](88, 0, 0, 0, 4), 0, 5)  # Terminate
  if ($got -ne '1') { return "DataRow carries [$got], want 1" }
  $null
}
function Test-PgPort { # a real SELECT 1 in the PostgreSQL wire protocol over the published port, answered within 10 s
  $end = (Get-Date).AddSeconds(10)
  while ((Get-Date) -lt $end) {
    $c = [Net.Sockets.TcpClient]::new()
    try {
      $left = [Math]::Max(500, [int]($end - (Get-Date)).TotalMilliseconds)
      if ($c.ConnectAsync('127.0.0.1', 15432).Wait($left)) {
        $s = $c.GetStream(); $s.ReadTimeout = $left
        $why = Invoke-PgSelect1 $s
        if (-not $why) { "APP port answers SELECT 1: DataRow 1, ReadyForQuery"; return $true }
        "APP port: $why"
      }
    } catch { "APP port: $($_.Exception.Message)" } finally { $c.Dispose() }
    Start-Sleep 1
  }
  $false
}
function Check-PgPort($failMsg) { # Test-PgPort prints progress lines, its last output is the result
  $r = @(Test-PgPort)
  $r | Select-Object -SkipLast 1
  if ($r[-1] -ne $true) { Fail $failMsg }
}
function Wait-Http($sec) {
  $d = (Get-Date).AddSeconds($sec)
  while ((Get-Date) -lt $d) {
    try { if ((Invoke-WebRequest -UseBasicParsing -TimeoutSec 5 http://127.0.0.1:18080/).StatusCode -eq 200) { return $true } } catch { }
    Start-Sleep 2
  }
  $false
}
function Bench($name, $bargs) {
  Start-Phase $name
  $o = & $Podman exec pg pgbench -U postgres @bargs postgres 2>&1 | Out-String
  $rc = $LASTEXITCODE
  ($o -split "`n") | Where-Object { $_ -match 'tps|transactions' }
  if ($rc -ne 0) { ($o -split "`n") | Select-Object -Last 5; Fail "postgres: $name exit $rc" }
  Stop-Phase $name
}
try {
  Cleanup
  # --- Java
  Start-Phase java
  $b64 = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes(((Get-Content -Raw "$AppsDir\java-check.sh") -replace "`r", '')))
  $o = & $Podman run --rm -e JVM_DIAG=0 docker.io/library/eclipse-temurin:21-jdk sh -c "echo $b64 | base64 -d >/tmp/c.sh && sh /tmp/c.sh" 2>&1 | Out-String
  $o
  foreach ($w in (Get-Content "$AppsDir\java-check.expected" | Where-Object { $_ })) { if (-not $o.Contains($w)) { Fail "java: missing line: $w" } }
  if ($o -match 'hs_err_') { Fail 'java: JVM crash report (hs_err_)' }
  Stop-Phase java

  # --- Postgres
  Start-Phase pg-start
  & $Podman volume create pgvol | Out-Null
  & $Podman run -d --name pg -e POSTGRES_HOST_AUTH_METHOD=trust -e PGDATA=/v/pg -v pgvol:/v -p 127.0.0.1:15432:5432 $PG | Out-Null
  if ($LASTEXITCODE -ne 0) { Fail 'postgres: run' }
  if (Wait-Ready pg 300) { Stop-Phase pg-ready } else { Fail 'postgres: not ready in 300 s'; Diag pg }
  Bench pgbench-init @('-i', '-s', '5')
  Bench pgbench-rw @('-c', '4', '-T', '20')
  Bench pgbench-ro @('-S', '-c', '4', '-T', '20')
  Start-Phase port-before-restart
  Check-PgPort 'postgres: SELECT 1 on port 15432 gets no answer from the host'
  Stop-Phase port-before-restart
  Start-Phase pg-restart
  & $Podman restart pg | Out-Null
  if ($LASTEXITCODE -ne 0) { Fail 'postgres: restart' }
  if (Wait-Ready pg 300) { Stop-Phase pg-restart-ready } else { Fail 'postgres: not ready after restart in 300 s'; Diag pg }
  $n = (& $Podman exec pg psql -U postgres -h 127.0.0.1 -tAc 'select count(*) from pgbench_accounts' 2>&1 | Out-String).Trim()
  "APP rows after restart: $n"
  if ($n -ne '500000') { Fail "postgres: pgbench_accounts has [$n] rows after restart, want 500000" }
  Start-Phase port-after-restart
  Check-PgPort 'postgres: SELECT 1 on port 15432 gets no answer from the host after restart'
  Stop-Phase port-after-restart
  # Engine restart: the volume outlives the engine, the published port comes back with the container.
  & $Podman exec pg psql -U postgres -h 127.0.0.1 -qc "create table ck(v text); insert into ck values ('engine-restart')" 2>&1 | Out-Null
  if ($LASTEXITCODE -ne 0) { Fail 'postgres: writing the check row' }
  Start-Phase engine-restart
  if (-not $EngineCtl) { Fail 'engine restart: no -EngineCtl given' }
  else {
    & $EngineCtl restart
    $d = (Get-Date).AddSeconds(120)
    do { & $Podman info *> $null; $up = ($LASTEXITCODE -eq 0); if (-not $up) { Start-Sleep 2 } } while (-not $up -and (Get-Date) -lt $d)
    if (-not $up) { Fail 'engine restart: the engine does not answer in 120 s' }
    Stop-Phase engine-restart
    & $Podman start pg | Out-Null
    if ($LASTEXITCODE -ne 0) { Fail 'postgres: start after the engine restart' }
    if (Wait-Ready pg 300) { Stop-Phase pg-engine-restart-ready } else { Fail 'postgres: not ready after the engine restart in 300 s'; Diag pg }
    $v = (& $Podman exec pg psql -U postgres -h 127.0.0.1 -tAc 'select v from ck' 2>&1 | Out-String).Trim()
    "APP row after engine restart: $v"
    if ($v -ne 'engine-restart') { Fail "postgres: row after the engine restart is [$v], want engine-restart" }
    $n = (& $Podman exec pg psql -U postgres -h 127.0.0.1 -tAc 'select count(*) from pgbench_accounts' 2>&1 | Out-String).Trim()
    if ($n -ne '500000') { Fail "postgres: pgbench_accounts has [$n] rows after the engine restart, want 500000" }
    Start-Phase port-after-engine-restart
    Check-PgPort 'postgres: SELECT 1 on port 15432 gets no answer from the host after the engine restart'
    Stop-Phase port-after-engine-restart
  }
  & $Podman rm -f pg | Out-Null; & $Podman volume rm -f pgvol | Out-Null

  # --- nginx
  Start-Phase nginx-start
  & $Podman run -d --name web -p 127.0.0.1:18080:80 docker.io/library/nginx:alpine | Out-Null
  if ($LASTEXITCODE -ne 0) { Fail 'nginx: run' }
  if (Wait-Http 60) { Stop-Phase nginx-200 } else { Fail 'nginx: no 200 in 60 s'; Diag web }
  Start-Phase nginx-restart
  & $Podman restart web | Out-Null
  if ($LASTEXITCODE -ne 0) { Fail 'nginx: restart' }
  if (Wait-Http 60) { Stop-Phase nginx-restart-200 } else { Fail 'nginx: no 200 in 60 s after restart'; Diag web }

  # --- healthchecks, run by the engine's own loop (engine/healthcheck-loop.sh, ADR 0011); twin of the Linux part
  function Health($c) { (& $Podman inspect -f '{{.State.Health.Status}}' $c 2>&1 | Out-String).Trim() }
  function Health-Wait($c, $want, $sec) {
    $d = (Get-Date).AddSeconds($sec)
    while ((Get-Date) -lt $d) { $script:hlast = Health $c; if ($script:hlast -eq $want) { return $true }; Start-Sleep 2 }
    $false
  }
  Start-Phase healthcheck
  & $Podman run -d --name hc --health-cmd true --health-interval 2s $IMG sleep 120 | Out-Null
  if ($LASTEXITCODE -ne 0) { Fail 'healthcheck: run hc' }
  if (-not (Health-Wait hc healthy 60)) { Fail "healthcheck: --health-cmd true not healthy in 60 s; last status [$script:hlast]" }
  & $Podman run -d --name hcbad --health-cmd false --health-interval 2s --health-retries 2 $IMG sleep 120 | Out-Null
  if ($LASTEXITCODE -ne 0) { Fail 'healthcheck: run hcbad' }
  if (-not (Health-Wait hcbad unhealthy 60)) { Fail "healthcheck: --health-cmd false not unhealthy in 60 s; last status [$script:hlast]" }
  & $Podman rm -f hc hcbad *> $null
  Stop-Phase healthcheck

  # Every started container with a healthcheck gets its scheduler (engine-healthcheck-missed: run 47475508103 left one
  # "starting" for 60 s): many started at once, one stopped and started again, and some started right after an engine start.
  function Want($n) { if ([int]($n -replace '^\D+') % 2 -eq 0) { 'healthy' } else { 'unhealthy' } }
  function Hc-Start([string[]]$names) { # in parallel, odd numbers with --health-cmd false, even with true
    $ps = foreach ($n in $names) {
      $c = if ((Want $n) -eq 'healthy') { 'true' } else { 'false' }
      Start-Process -FilePath $Podman -NoNewWindow -PassThru -RedirectStandardOutput "$env:TEMP\$n.out" -RedirectStandardError "$env:TEMP\$n.err" `
        -ArgumentList @('run', '-d', '--name', $n, '--health-cmd', $c, '--health-interval', '2s', '--health-retries', '1', $IMG, 'sleep', '600')
    }
    $ps | Wait-Process -Timeout 300 -ErrorAction SilentlyContinue
    foreach ($n in $names) {
      & $Podman container exists $n *> $null
      if ($LASTEXITCODE -ne 0) { Fail "healthcheck-burst: run ${n}: $("$(Get-Content "$env:TEMP\$n.err" -Raw -ErrorAction SilentlyContinue)".Trim())" }
    }
  }
  function Hc-Settle($sec, [string[]]$names) { # each must reach healthy (true) or unhealthy (false)
    $d = (Get-Date).AddSeconds($sec); $left = $names
    while ($left.Count -gt 0 -and (Get-Date) -lt $d) {
      Start-Sleep 2
      $left = @($left | Where-Object { (Health $_) -ne (Want $_) })
    }
    foreach ($n in $left) {
      Fail "healthcheck-burst: $n ($((& $Podman inspect -f '{{.ID}} health={{.State.Health.Status}} running={{.State.Running}} log={{len .State.Health.Log}}' $n 2>&1 | Out-String).Trim())) not $(Want $n) in $sec s"
    }
  }
  Start-Phase healthcheck-burst
  Hc-Start $HcBurst
  Hc-Settle 90 $HcBurst
  Stop-Phase healthcheck-burst-settled
  # Stop and start again: probes go on (the old scheduler may still sleep when the new start arrives).
  function Sig { (& $Podman inspect -f '{{range .State.Health.Log}}{{.Start}};{{end}}' hcb1 2>&1 | Out-String).Trim() }
  & $Podman stop -t 0 hcb1 *> $null; $s0 = Sig; & $Podman start hcb1 *> $null
  if ($LASTEXITCODE -ne 0) { Fail 'healthcheck-burst: start hcb1 again' }
  $d = (Get-Date).AddSeconds(60)
  do { $s1 = Sig; $probed = ($s1 -and $s1 -ne $s0); if (-not $probed) { Start-Sleep 2 } } while (-not $probed -and (Get-Date) -lt $d)
  if (-not $probed) { Fail "healthcheck-burst: no probe of hcb1 in 60 s after it was started again; health log [$s1]" }
  & $Podman rm -f -t 0 @HcBurst *> $null
  Stop-Phase healthcheck-burst-restart
  # Right after an engine start: the loop's first `podman ps` and its events reader race these starts.
  if ($EngineCtl) {
    & $EngineCtl restart *> $null
    $d = (Get-Date).AddSeconds(120)
    do { & $Podman info *> $null; $up = ($LASTEXITCODE -eq 0); if (-not $up) { Start-Sleep 1 } } while (-not $up -and (Get-Date) -lt $d)
    if (-not $up) { Fail 'healthcheck-burst: the engine does not answer in 120 s after its restart' }
    Hc-Start $HcRestart
    Hc-Settle 90 $HcRestart
  }
  Stop-Phase healthcheck-burst
} catch { Fail "script error: $_" } finally { Cleanup }
if (-not $script:failed) { 'APP PASS' }
exit ([int]$script:failed)
