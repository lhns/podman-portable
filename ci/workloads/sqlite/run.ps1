# SQLite with two writer processes on the shared folder (rollback journal with fcntl locks, WAL with a shared mmap'd -shm),
# with BEGIN IMMEDIATE and with plain autocommit inserts, against controls: a named volume (host-backed storage, two containers)
# and a tmpfs (inside the sandbox, two processes of one container).
$img = 'docker.io/library/python:3.12-slim'
if (Pull $img) {
  $dir = "$Share\sqlite"
  Remove-Item $dir -Recurse -Force -ErrorAction SilentlyContinue
  New-Item -ItemType Directory -Force $dir | Out-Null
  Copy-Item "$WorkloadDir\sqlw.py", "$WorkloadDir\tmpfs.sh" $dir
  $n = 2000
  $toolMount = @('-v', "$ShareGuest/sqlite:/tools:ro")
  # Not gated unless rows are lost or the file is damaged (SKIP rows with the result they would have): two writers on host-backed storage time out on Windows' own flush
  # cost, and Windows' own Python fails the same on the same disk (defects-2). The gate for that cost is sqlitediag (an engine
  # commit at most 1.5x a Windows commit).
  $infoOnly = 'sqlite-delete-two-writers', 'sqlite-wal-two-writers', 'sqlite-delete-autocommit-share', 'sqlite-wal-autocommit-share', 'sqlite-delete-control-volume', 'sqlite-delete-one-container-volume'
  # Verdict of one run from the writers' output lines, the exit codes and the check output.
  function Report([string]$cn, [string[]]$rc, [string]$logs, [string]$chk, [double]$secs) {
    $count = if ($chk -match 'COUNT (\d+)') { [int]$Matches[1] } else { -1 }
    $integ = if ($chk -match 'INTEGRITY (\S+)') { $Matches[1] } else { '?' }
    $failed = ([regex]::Matches($logs, 'errors (\d+)') | ForEach-Object { [int]$_.Groups[1].Value } | Measure-Object -Sum).Sum
    $lost = (2 * $n) - $failed - $count
    $err = if ($logs -match 'first_error (\S[^/]*)') { $Matches[1].Trim() } else { '-' }
    $ok = (($rc -join '') -eq '00') -and $count -eq (2 * $n) -and $integ -eq 'ok'
    $w = ([regex]::Matches($logs, 'WRITER \w+ rows \d+ errors \d+ secs [\d.]+') | ForEach-Object { $_.Value -replace 'WRITER (\w+) rows \d+ errors (\d+) secs ([\d.]+)', '$1:$2err/$3s' }) -join ' '
    $d = "failed inserts $failed (counted BUSY after the 10 s timeout, not data loss), committed rows missing $lost; exits $($rc -join ',') count $count/$(2 * $n) integrity $integ in $secs s; writers $w; first error: $err"
    # A lost committed row or a damaged file is never a flush cost: those still fail the rows that are otherwise not gated.
    if ($infoOnly -contains $cn -and $lost -eq 0 -and $integ -eq 'ok') { Skip $cn "not gated, would be $(if ($ok) { 'PASS' } else { 'FAIL' }): $d" } else { Check $cn $ok $d }
  }
  # Two containers at the same time on $dbArgs (a -v of the share folder or of a named volume).
  function Test-TwoWriters([string]$cn, [string]$db, [string]$mode, [string]$txn, [string[]]$dbArgs) {
    $names = 'wl-sqlw-a', 'wl-sqlw-b'
    try {
      & $podman rm -f @names *> $null
      $base = $toolMount + $dbArgs
      $o = & $podman run --rm @base $img python /tools/sqlw.py init "/d/$db" $mode 2>&1 | Out-String
      if ($LASTEXITCODE -ne 0) { Check $cn $false "init exit ${LASTEXITCODE}: $($o.Trim())"; return }
      $t = Get-Date
      # Foreground runs in jobs: the output comes back through the client.
      $jobs = foreach ($w in 'A', 'B') {
        Start-Job { param($p, $a) & $p @a 2>&1; "EXIT $LASTEXITCODE" } -ArgumentList $podman, (@('run', '--rm', '--name', "wl-sqlw-$($w.ToLower())") + $base + @($img, 'python', '/tools/sqlw.py', 'write', "/d/$db", $mode, "$n", $w, $txn))
      }
      $null = Wait-Job $jobs -Timeout 900
      $outs = foreach ($j in $jobs) { @(Receive-Job $j -Keep) -join ' ' }
      $rc = foreach ($x in $outs) { if ($x -match 'EXIT (\d+)') { $Matches[1] } else { 'timeout' } }
      $jobs | Stop-Job; $jobs | Remove-Job -Force
      $secs = [math]::Round(((Get-Date) - $t).TotalSeconds, 1)
      $chk = & $podman run --rm @base $img python /tools/sqlw.py check "/d/$db" $mode 2>&1 | Out-String
      Report $cn $rc ($outs -join ' / ') $chk $secs
    } finally { & $podman rm -f @names *> $null }
  }
  function Test-Tmpfs([string]$cn, [string]$mode, [string]$txn) {
    $t = Get-Date
    $o = & $podman run --rm @toolMount --tmpfs /d:size=256m,exec $img sh /tools/tmpfs.sh /d/t.db $mode $txn $n 2>&1 | Out-String
    $secs = [math]::Round(((Get-Date) - $t).TotalSeconds, 1)
    $rc = [regex]::Matches($o, 'EXIT (\d+)') | ForEach-Object { $_.Groups[1].Value }
    Report $cn $rc $o $o $secs
  }
  $shareArgs = @('-v', "$ShareGuest/sqlite:/d")
  Test-TwoWriters 'sqlite-delete-two-writers' 'delete.db' 'DELETE' 'immediate' $shareArgs
  Test-TwoWriters 'sqlite-wal-two-writers' 'wal.db' 'WAL' 'immediate' $shareArgs
  Test-TwoWriters 'sqlite-delete-autocommit-share' 'delete-auto.db' 'DELETE' 'auto' $shareArgs
  Test-TwoWriters 'sqlite-wal-autocommit-share' 'wal-auto.db' 'WAL' 'auto' $shareArgs
  Test-Tmpfs 'sqlite-delete-control-tmpfs' 'DELETE' 'immediate'
  Test-Tmpfs 'sqlite-wal-control-tmpfs' 'WAL' 'immediate'
  Test-Tmpfs 'sqlite-delete-autocommit-control-tmpfs' 'DELETE' 'auto'
  $vol = 'wl-sqlite-vol'
  try {
    & $podman volume create $vol *> $null
    $volArgs = @('-v', "${vol}:/d")
    Test-TwoWriters 'sqlite-wal-control-volume' 'wal.db' 'WAL' 'immediate' $volArgs
    Test-TwoWriters 'sqlite-delete-control-volume' 'delete.db' 'DELETE' 'immediate' $volArgs
    # Discriminators for the DELETE failures: two processes of ONE container on the same volume (two containers or host-backed
    # storage?), and one writer alone (the cost of a rollback-journal commit on host-backed storage).
    $t = Get-Date
    $o = & $podman run --rm @toolMount @volArgs $img sh /tools/tmpfs.sh /d/one.db DELETE immediate $n 2>&1 | Out-String
    Report 'sqlite-delete-one-container-volume' ([regex]::Matches($o, 'EXIT (\d+)') | ForEach-Object { $_.Groups[1].Value }) $o $o ([math]::Round(((Get-Date) - $t).TotalSeconds, 1))
    $o = (& $podman run --rm @toolMount @volArgs $img sh -c "python /tools/sqlw.py init /d/solo.db DELETE && python /tools/sqlw.py write /d/solo.db DELETE $n A immediate" 2>&1 | Out-String).Trim()
    $s = if ($o -match 'secs ([\d.]+)') { [double]::Parse($Matches[1], [Globalization.CultureInfo]::InvariantCulture) } else { 0 }
    Skip 'sqlite-delete-single-writer-volume' ("one writer, $n commits in $s s = {0:N1} ms per rollback-journal commit; $o" -f (1000 * $s / $n))
  } finally { & $podman volume rm -f $vol *> $null }
  # What Windows sees of the files afterwards (-wal and -shm are usually gone after the last close).
  $files = @(Get-ChildItem $dir -Filter '*.db*' -ErrorAction SilentlyContinue)
  Skip 'windows-view-of-db-files' (($files | ForEach-Object { "$($_.Name)=$($_.Length)" }) -join ' ')
  Copy-Item "$dir\wal.db" "$Out\wal.db" -ErrorAction SilentlyContinue
}
