# App check on Windows: Java, postgres (restart, port from the host) and nginx through the launcher's podman. Prints a timing
# line per step ("APP TIME <step> <s> s") and "APP FAIL <what>" per failure; the exit code is 1 on any failure.
# Linux twin: ci/app-check.sh.
param([Parameter(Mandatory)][string]$Podman, [string]$AppsDir = "$PSScriptRoot\..\tests\apps")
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
function Cleanup { & $Podman rm -f pg web pgdiag *> $null; & $Podman volume rm -f pgvol *> $null }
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
function Test-PgPort { # the SSLRequest of the PostgreSQL protocol to the published port: one byte, N or S, within 10 s
  $end = (Get-Date).AddSeconds(10)
  while ((Get-Date) -lt $end) {
    $c = [Net.Sockets.TcpClient]::new()
    try {
      $left = [Math]::Max(500, [int]($end - (Get-Date)).TotalMilliseconds)
      if ($c.ConnectAsync('127.0.0.1', 15432).Wait($left)) {
        $s = $c.GetStream(); $s.ReadTimeout = $left
        $s.Write([byte[]](0, 0, 0, 8, 4, 0xD2, 0x16, 0x2F), 0, 8)
        $b = $s.ReadByte()
        if ($b -eq 78 -or $b -eq 83) { "APP port answers $([char]$b)"; return $true }
        "APP port answered byte $b"
      }
    } catch { "APP port: $($_.Exception.Message)" } finally { $c.Dispose() }
    Start-Sleep 1
  }
  $false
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
  & $Podman run -d --name pg -e POSTGRES_PASSWORD=pw -e PGDATA=/v/pg -v pgvol:/v -p 127.0.0.1:15432:5432 $PG | Out-Null
  if ($LASTEXITCODE -ne 0) { Fail 'postgres: run' }
  if (Wait-Ready pg 300) { Stop-Phase pg-ready } else { Fail 'postgres: not ready in 300 s'; Diag pg }
  Bench pgbench-init @('-i', '-s', '5')
  Bench pgbench-rw @('-c', '4', '-T', '20')
  Bench pgbench-ro @('-S', '-c', '4', '-T', '20')
  Start-Phase port-before-restart
  if (-not (Test-PgPort)) { Fail 'postgres: port 15432 does not answer from the host' }
  Stop-Phase port-before-restart
  Start-Phase pg-restart
  & $Podman restart pg | Out-Null
  if ($LASTEXITCODE -ne 0) { Fail 'postgres: restart' }
  if (Wait-Ready pg 300) { Stop-Phase pg-restart-ready } else { Fail 'postgres: not ready after restart in 300 s'; Diag pg }
  $n = (& $Podman exec pg psql -U postgres -h 127.0.0.1 -tAc 'select count(*) from pgbench_accounts' 2>&1 | Out-String).Trim()
  "APP rows after restart: $n"
  if ($n -ne '500000') { Fail "postgres: pgbench_accounts has [$n] rows after restart, want 500000" }
  Start-Phase port-after-restart
  if (-not (Test-PgPort)) { Fail 'postgres: port 15432 does not answer from the host after restart' }
  Stop-Phase port-after-restart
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
} catch { Fail "script error: $_" } finally { Cleanup }
if (-not $script:failed) { 'APP PASS' }
exit ([int]$script:failed)
