# Runs in the background as the runner's admin while cleanstorm runs (gvisor-windows node
# platform-commit-edge-stuck-engine): every 60 s it pushes what a lost runner would otherwise take with it to the branch
# $Branch of this repository: the engine's Go scheduler lines (GODEBUG schedtrace) and panics, the workload's log lines,
# the memory samples, and a summary of each Sentry stack dump (goroutines by state and top frames). Small text only.
param([string]$Branch, [string]$Repo, [string]$Out = 'C:\wl\out')
$ErrorActionPreference = 'Continue'
$dir = 'C:\wl\pusher'
git clone -q --depth 1 "https://x-access-token:$($env:GH_TOKEN)@github.com/$Repo.git" $dir 2>$null
Set-Location $dir
git checkout -q --orphan $Branch
git rm -rq --cached . 2>$null | Out-Null
Get-ChildItem -Force | Where-Object { $_.Name -ne '.git' } | Remove-Item -Recurse -Force
git config user.name 'cleanstorm pusher'; git config user.email 'pusher@invalid'
$logs = 'C:\Users\ci-std\AppData\Local\podman-portable\instances\default\logs'
$done = @{}
function Summary([string]$f) {
  $t = Get-Content -Raw $f
  $byState = @{}; $byTop = @{}
  foreach ($g in ($t -split "`r?`n`r?`ngoroutine ")) {
    $l = $g -split "`r?`n"
    if ($l[0] -match '\[([^\],]+)') { $s = $Matches[1] } else { continue }
    $byState[$s] = 1 + [int]$byState[$s]
    $fr = @($l[1..12] | Where-Object { $_ -and -not $_.StartsWith("`t") } | ForEach-Object { ($_ -replace '\(0x.*|\(\.\.\.\)', '') -replace 'gvisor.dev/gvisor/pkg/', '' } | Select-Object -First 5)
    $k = "$s | $($fr -join ' < ')"
    $byTop[$k] = 1 + [int]$byTop[$k]
  }
  "states: " + (($byState.GetEnumerator() | Sort-Object Value -Descending | ForEach-Object { "$($_.Key)=$($_.Value)" }) -join ' ')
  $byTop.GetEnumerator() | Sort-Object Value -Descending | Select-Object -First 40 | ForEach-Object { "$($_.Value) $($_.Key)" }
}
while ($true) {
  Start-Sleep 60
  try {
    $err = Get-ChildItem "$logs\*.err" -ErrorAction SilentlyContinue
    foreach ($e in $err) {
      Select-String -Path $e.FullName -Pattern '^(SCHED |panic: |fatal error: )' | ForEach-Object { $_.Line } | Set-Content "$dir\sched-$($e.BaseName).txt"
    }
    foreach ($n in 'results.txt', 'mem-samples.txt') { if (Test-Path "$Out\$n") { Copy-Item "$Out\$n" $dir -Force } }
    if (Test-Path "$Out\workload.log") { Get-Content "$Out\workload.log" -Tail 400 | Set-Content "$dir\workload-tail.txt" }
    foreach ($s in Get-ChildItem $Out -Filter 'stacks-*.stacks.txt' -Recurse -ErrorAction SilentlyContinue) {
      $key = "$($s.FullName)|$($s.Length)"
      if (-not $done[$key] -and ((Get-Date) - $s.LastWriteTime).TotalSeconds -gt 20) {
        $done[$key] = 1
        Summary $s.FullName | Set-Content "$dir\summary-$($s.BaseName).txt"
      }
    }
    git add -A 2>$null | Out-Null
    git commit -qm "cleanstorm data $(Get-Date -Format HH:mm:ss)" 2>$null | Out-Null
    git push -q origin "HEAD:refs/heads/$Branch" 2>$null
  } catch {}
}
