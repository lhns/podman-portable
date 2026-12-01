# SQLite with two writer processes (two containers, one sandbox) on the shared folder (rollback journal with fcntl locks,
# WAL with a shared mmap'd -shm) and on a named volume as control.
$img = 'docker.io/library/python:3.12-slim'
if (Pull $img) {
  $dir = "$Share\sqlite"
  Remove-Item $dir -Recurse -Force -ErrorAction SilentlyContinue
  New-Item -ItemType Directory -Force $dir | Out-Null
  Copy-Item "$WorkloadDir\sqlw.py" "$dir\sqlw.py"
  $n = 2000
  # One run: init, two concurrent writers, check. $dbMount is the -v source of the /d folder (share path or volume name).
  function Test-TwoWriters([string]$cn, [string]$name, [string]$mode, [string]$dbMount) {
    $base = @('-v', "$ShareGuest/sqlite:/tools:ro", '-v', "${dbMount}:/d")
    $db = "/d/$name.db"
    $names = 'wl-sqlw-a', 'wl-sqlw-b'
    try {
      & $podman rm -f @names *> $null
      $o = & $podman run --rm @base $img python /tools/sqlw.py init $db $mode 2>&1 | Out-String
      if ($LASTEXITCODE -ne 0) { Check $cn $false "init exit ${LASTEXITCODE}: $($o.Trim())"; return }
      $t = Get-Date
      # Foreground runs in jobs: the output comes back through the client, not through podman logs.
      $jobs = foreach ($w in 'A', 'B') {
        Start-Job { param($p, $a) & $p @a 2>&1; "EXIT $LASTEXITCODE" } -ArgumentList $podman, (@('run', '--rm', '--name', "wl-sqlw-$($w.ToLower())") + $base + @($img, 'python', '/tools/sqlw.py', 'write', $db, $mode, "$n", $w))
      }
      $null = Wait-Job $jobs -Timeout 600
      $outs = foreach ($j in $jobs) { @(Receive-Job $j -Keep) -join ' ' }
      $rc = foreach ($o in $outs) { if ($o -match 'EXIT (\d+)') { $Matches[1] } else { 'timeout' } }
      $jobs | Stop-Job; $jobs | Remove-Job -Force
      $secs = [math]::Round(((Get-Date) - $t).TotalSeconds, 1)
      $logs = $outs -join ' / '
      Log "sqlite $name writers: $logs"
      $chk = & $podman run --rm @base $img python /tools/sqlw.py check $db $mode 2>&1 | Out-String
      $count = if ($chk -match 'COUNT (\d+)') { [int]$Matches[1] } else { -1 }
      $integ = if ($chk -match 'INTEGRITY (\S+)') { $Matches[1] } else { '?' }
      $ok = (($rc -join '') -eq '00') -and $count -eq (2 * $n) -and $integ -eq 'ok'
      $err = if ($logs -match 'first_error (\S[^/]*)') { $Matches[1].Trim() } else { '-' }
      $failed = ([regex]::Matches($logs, 'errors (\d+)') | ForEach-Object { [int]$_.Groups[1].Value } | Measure-Object -Sum).Sum
      $lost = (2 * $n) - $failed - $count
      Check $cn $ok "failed inserts $failed, committed rows missing $lost (a failed insert is a counted BUSY, not data loss); exits $($rc -join ',') count $count/$(2 * $n) integrity $integ in $secs s; first error: $err; writers: $($logs.Substring(0, [math]::Min(300, $logs.Length)))"
    } finally { & $podman rm -f @names *> $null }
  }
  Test-TwoWriters 'sqlite-delete-two-writers' 'delete' 'DELETE' "$ShareGuest/sqlite"
  Test-TwoWriters 'sqlite-wal-two-writers' 'wal' 'WAL' "$ShareGuest/sqlite"
  $vol = 'wl-sqlite-vol'
  try {
    & $podman volume create $vol *> $null
    Test-TwoWriters 'sqlite-wal-control-volume' 'wal-control-volume' 'WAL' $vol
    Test-TwoWriters 'sqlite-delete-control-volume' 'delete-control-volume' 'DELETE' $vol
  } finally { & $podman volume rm -f $vol *> $null }
  # What Windows sees of the files afterwards (the WAL one has been closed by the last connection, so -wal and -shm are usually gone).
  $files = @(Get-ChildItem $dir -Filter 'delete.db*' -ErrorAction SilentlyContinue) + @(Get-ChildItem $dir -Filter 'wal.db*' -ErrorAction SilentlyContinue)
  Skip 'windows-view-of-db-files' (($files | ForEach-Object { "$($_.Name)=$($_.Length)" }) -join ' ')
  Copy-Item "$dir\wal.db" "$Out\wal.db" -ErrorAction SilentlyContinue
}
