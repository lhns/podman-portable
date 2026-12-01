# MariaDB 11.4 on a named volume with O_DIRECT and native AIO: start, which I/O path it takes, mariadb-slap, durability over restarts.
$img = 'docker.io/library/mariadb:11.4'
$srv = $null; $ctr = 'wl-maria'; $vol = 'wl-maria-data'; $pw = 'wlpass'
function Maria([string]$sql) { & $podman exec $ctr mariadb -h127.0.0.1 -uroot "-p$pw" -N -B -e $sql 2>&1 | Out-String }
# Ready = the real server (the init phase's temporary server has no TCP) answers a ping over TCP.
function Wait-Maria([int]$sec) { Wait-Until $sec { & $podman exec $ctr mariadb-admin -h127.0.0.1 -uroot "-p$pw" ping *> $null; $LASTEXITCODE -eq 0 } }
function Start-Maria([string[]]$serverArgs) {
  & $podman rm -f $ctr *> $null
  if ($script:srv) { Stop-Job $script:srv; Remove-Job $script:srv -Force }
  # Foreground in a job: podman logs of detached containers comes back empty here, the client's attach does not.
  $script:srv = Start-Job { param($p, $a) & $p @a 2>&1; "EXIT $LASTEXITCODE" } -ArgumentList $podman, (@('run', '--name', $ctr, '-v', "${vol}:/var/lib/mysql", '-e', "MARIADB_ROOT_PASSWORD=$pw", $img) + $serverArgs)
  $t = Get-Date
  $up = Wait-Maria 300
  Log "mariadb ($($serverArgs -join ' ')) ready=$up after $([int]((Get-Date) - $t).TotalSeconds) s"
  $up
}
if (Pull $img) {
  try {
    & $podman volume rm -f $vol *> $null
    $direct = @('--innodb-flush-method=O_DIRECT', '--innodb-use-native-aio=1')
    $up = Start-Maria $direct
    $log = @(Receive-Job $srv -Keep) -join "`n"
    $log | Set-Content "$Out\mariadb-direct.log"
    if ($up) { Check 'mariadb-starts' $true "ready with $($direct -join ' ')" }
    else {
      $tail = ($log -split "`n" | Where-Object { $_ -match 'ERROR|Warning|InnoDB' } | Select-Object -Last 6) -join ' / '
      Check 'mariadb-starts' $false "not ready in 300 s with O_DIRECT + native AIO: $tail"
      # Isolate the cause: the same with the defaults (fsync, whatever AIO the image picks).
      & $podman rm -f $ctr *> $null; & $podman volume rm -f $vol *> $null
      $up2 = Start-Maria @()
      @(Receive-Job $srv -Keep) | Set-Content "$Out\mariadb-default.log"
      if ($up2) { Skip 'mariadb-starts-with-defaults' 'starts with the default flush method and AIO: O_DIRECT or native AIO is the cause' }
      else { Skip 'mariadb-starts-with-defaults' 'does not start with the defaults either (see mariadb-default.log)' }
      $up = $up2
    }
    if ($up) {
      $vars = (Maria 'SELECT @@innodb_flush_method, @@innodb_use_native_aio, @@version').Trim() -replace '\s+', ' '
      $aio = ($log -split "`n" | Where-Object { $_ -match 'aio|uring|O_DIRECT|innodb_flush|direct' } | ForEach-Object { ($_ -replace '^\S+\s+\S+\s+', '').Trim() }) -join ' / '
      Check 'io-path' ($vars -match 'O_DIRECT') "vars: $vars; log: $aio"
      if ($aio -match 'simulated|fall|disabled|not supported|without|Failed|failed' -or $aio -notmatch 'uring|native') { Skip 'io-path-note' "AIO fell back or is unreported: $aio" }

      $t = Get-Date
      $o = & $podman exec $ctr mariadb-slap -h127.0.0.1 -uroot "-p$pw" --concurrency=8 --iterations=3 --number-of-queries=2000 --auto-generate-sql --auto-generate-sql-load-type=mixed 2>&1 | Out-String
      $rc = $LASTEXITCODE
      $secs = [int]((Get-Date) - $t).TotalSeconds
      $o | Set-Content "$Out\mariadb-slap.txt"
      $avg = if ($o -match 'Average number of seconds to run all queries: (\S+)') { $Matches[1] } else { '?' }
      $errTail = if ($rc) { ': ' + (($o.Trim() -split "`n" | Select-Object -Last 3) -join ' / ') } else { '' }
      Check 'slap' ($rc -eq 0) "exit $rc in $secs s, average per iteration $avg s$errTail"

      # Durability: 10000 rows, then a restart, then a stop and a start of the same volume.
      $s = Maria 'CREATE DATABASE IF NOT EXISTS wl; CREATE TABLE wl.t (id INT PRIMARY KEY, v VARCHAR(100)); INSERT INTO wl.t SELECT seq, REPEAT("x", 100) FROM seq_1_to_10000;'
      if ($LASTEXITCODE -ne 0) { Check 'durability-load' $false $s.Trim() }
      else {
        function Verify([string]$check, [string]$what) {
          $c = (Maria 'CHECK TABLE wl.t; SELECT count(*) FROM wl.t;').Trim() -replace '\s+', ' '
          Check $check (($c -match 'status OK') -and ($c -match '\b10000$')) "$what`: $c"
        }
        $t = Get-Date
        & $podman restart $ctr *> $null; $rrc = $LASTEXITCODE
        $up = Wait-Maria 300
        Log "restart took $([int]((Get-Date) - $t).TotalSeconds) s, ready=$up"
        if ($up) { Verify 'durability-after-restart' "podman restart exit $rrc" }
        else { Check 'durability-after-restart' $false "not ready after restart (exit $rrc): $((@(Receive-Job $srv -Keep) | Select-Object -Last 8) -join ' / ')" }
        $t = Get-Date
        & $podman stop -t 60 $ctr *> $null; $src = $LASTEXITCODE
        $stopSecs = [int]((Get-Date) - $t).TotalSeconds
        & $podman start $ctr *> $null
        $up = Wait-Maria 300
        if ($up) { Verify 'durability-after-stop-start' "stop -t 60 exit $src in $stopSecs s" }
        else { Check 'durability-after-stop-start' $false "not ready after stop+start (stop exit $src in $stopSecs s): $((@(Receive-Job $srv -Keep) | Select-Object -Last 8) -join ' / ')" }
      }
    }
  } finally {
    if ($srv) { @(Receive-Job $srv -Keep) | Select-Object -Last 300 | Set-Content "$Out\mariadb-final.log"; Stop-Job $srv; Remove-Job $srv -Force }
    & $podman rm -f $ctr *> $null; & $podman volume rm -f $vol *> $null
  }
}
