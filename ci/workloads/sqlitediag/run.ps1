# Diagnosis of the sqlite workload's rollback-journal busy timeouts (podman-portable node engine-sqlite-rollback-lock):
# - hold control: two writers on a tmpfs, each holding its transaction 15 ms (a slow store's commit time on a fast store);
#   stock Linux Podman runs the same (workloads.yml job sqlite-linux), so the busy timeouts can be compared at equal commit time;
# - the cost of one commit on the share, a volume and a tmpfs, whole and step by step (sqlite/diag.sh, sqlite/steps.py);
# - per-syscall and per-host-call counts (GVISOR_PROFSTATS) of one writer's 1000 rollback-journal commits on a volume.
# The native Windows floor (the same scripts under Windows Python on the runner's disk) comes from prepare.ps1.
$img = 'docker.io/library/python:3.12-slim'
$sq = "$WorkloadDir\..\sqlite"
if (Pull $img) {
  $dir = "$Share\sqlitediag"
  Remove-Item $dir -Recurse -Force -ErrorAction SilentlyContinue
  New-Item -ItemType Directory -Force "$dir\db" | Out-Null
  Copy-Item "$sq\sqlw.py", "$sq\tmpfs.sh", "$sq\steps.py", "$sq\diag.sh" $dir
  $toolMnt = @('-v', "$ShareGuest/sqlitediag:/tools:ro")
  $vol = 'wl-sqd-vol'
  & $podman volume create $vol *> $null
  function Lines([string]$o, [string]$re) { (($o -split "`r?`n") | Where-Object { $_ -match $re }) -join ' / ' }
  # Hold control: 1000 rows each, 15 ms inside each transaction.
  foreach ($h in 0, 15) {
    $t = Get-Date
    $o = & $podman run --rm @toolMnt --tmpfs /d:size=256m $img sh /tools/tmpfs.sh /d/t.db DELETE immediate 1000 $h 2>&1 | Out-String
    $ok = ([regex]::Matches($o, 'EXIT 0')).Count -eq 2
    $d = "$([math]::Round(((Get-Date) - $t).TotalSeconds)) s: " + (Lines $o 'WRITER|COUNT')
    # With the hold, busy timeouts are expected: stock Linux Podman gets them too (SQLite's polling busy handler).
    if ($h) { Skip "hold-$h-ms-tmpfs-two-writers" $d } else { Check "hold-$h-ms-tmpfs-two-writers" $ok $d }
  }
  # A rollback-journal commit in the engine must cost no more than 1.5 times one under Windows Python on the same disk
  # (prepare.ps1 measured that before the engine started): SQLite's busy timeouts follow from the host's commit cost.
  $nat = Get-Content "$Out\native.txt" -ErrorAction SilentlyContinue | Where-Object { $_ -match '^solo-DELETE .*txn_ms ([\d.]+)/' } | ForEach-Object { [double]$Matches[1] }
  foreach ($c in @(@('share', @('-v', "$ShareGuest/sqlitediag/db:/d")), @('volume', @('-v', "${vol}:/d")), @('tmpfs', @('--tmpfs', '/d:size=256m')))) {
    $o = & $podman run --rm @toolMnt @($c[1]) $img sh /tools/diag.sh /d 500 2>&1 | Out-String
    Check "commit-cost-$($c[0])" ($o -match 'STEPS') (Lines $o 'SOLO|STEPS')
    if ($c[0] -ne 'tmpfs' -and $o -match 'SOLO DELETE WRITER .*txn_ms ([\d.]+)/') {
      $ms = [double]$Matches[1]
      $r = if ($nat) { $ms / [math]::Max(0.1, $nat) } else { 0 }
      Check "delete-commit-vs-native-$($c[0])" ($nat -and $r -le 1.5) ("engine {0} ms, Windows Python {1} ms per rollback-journal commit (median): {2:N2}x" -f $ms, $nat, $r)
    }
  }
  # Profile: an engine started with GVISOR_PROFSTATS writes its counters to its log at exit.
  $logs = "$env:LOCALAPPDATA\podman-portable\instances\default\logs"
  $env:GVISOR_PROFSTATS = '1'
  $up = Restart-Engine
  Remove-Item Env:GVISOR_PROFSTATS
  if ($up) {
    $o = & $podman run --rm @toolMnt -v "${vol}:/d" $img sh -c 'rm -f /d/p.db*; python /tools/sqlw.py init /d/p.db DELETE >/dev/null && python /tools/sqlw.py write /d/p.db DELETE 1000 A immediate' 2>&1 | Out-String
    & $Exe stop
    $err = Get-ChildItem $logs -Filter 'engine-*.err' | Sort-Object LastWriteTime | Select-Object -Last 1
    $prof = @(Get-Content $err.FullName | Where-Object { $_ -match '^PROFSTATS' })
    $prof | Set-Content "$Out\profstats-volume-1000-commits.txt"
    $top = $prof | Where-Object { $_ -match 'PROFSTATS (fsync|fdatasync|openat|unlinkat|unlink|fcntl|pwrite64|close|newfstatat|fstat) |winhost' }
    Check 'profstats-volume' ($prof.Count -gt 0) ("$($o.Trim()); " + (($top | ForEach-Object { ($_ -replace '^PROFSTATS\s+(key\s+)?', '') -replace '\s+', ' ' }) -join ' / '))
    $null = Restart-Engine
  } else { Check 'profstats-volume' $false 'engine did not restart with GVISOR_PROFSTATS' }
  & $podman volume rm -f $vol *> $null
  # The native floor from prepare.ps1.
  Get-Content "$Out\native.txt" -ErrorAction SilentlyContinue | ForEach-Object { Skip "native-$($_.Split(' ')[0])" ($_.Substring($_.IndexOf(' ') + 1)) }
}
