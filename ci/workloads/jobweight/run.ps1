# Probe (branch adr-memory-limit only, removed after): job CPU weights on plain Windows processes (the engine idles meanwhile).
& $podman stop --all *> $null  # nothing should run during the host probe
$o = 'host probe skipped (runs 47013855125, 47014772797)'
$o | Set-Content "$Out\jobweight.txt"
foreach ($l in ($o -split "`r?`n" | Where-Object { $_.Trim() })) { Skip 'jw' $l }

# --- the same question inside the engine: two containers with --cpu-shares, stub CPU per container (A's stubs are those that
# appear in the 4 s after A starts, B's those after B starts), measured while both run.
$alp = 'docker.io/library/alpine:3.20'; $py = 'docker.io/library/python:3.12-slim'
$null = (Pull $alp) -and (Pull $py)
$cpuB64 = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes(((Get-Content -Raw "$PSScriptRoot\..\oom\cpuwork.py") -replace "`r", '')))
function Stub-Cpu { $h = @{}; foreach ($s in @(Get-Process -ErrorAction SilentlyContinue | Where-Object { $_.ProcessName -like 'winstub-*' })) { try { $h[$s.Id] = $s.TotalProcessorTime.TotalSeconds } catch {} }; $h }
function Pair([string]$name, [string[]]$a, [string[]]$b, [string[]]$cmd) {
  # A's stubs: those busy in the 5 s after A starts (alone); B's: those busy after B starts that are not A's.
  & $podman rm -f wl-jw-a wl-jw-b *> $null
  & $podman run -d --name wl-jw-a @a @cmd *> $null
  Start-Sleep 3; $s0 = Stub-Cpu; Start-Sleep 3; $s1 = Stub-Cpu
  $ida = @($s1.Keys | Where-Object { $s1[$_] - $(if ($s0.ContainsKey($_)) { $s0[$_] } else { 0 }) -gt 0.3 })
  & $podman run -d --name wl-jw-b @b @cmd *> $null
  Start-Sleep 3; $s2 = Stub-Cpu; Start-Sleep 3; $s3 = Stub-Cpu
  $idb = @($s3.Keys | Where-Object { ($ida -notcontains $_) -and ($s3[$_] - $(if ($s2.ContainsKey($_)) { $s2[$_] } else { 0 }) -gt 0.1) })
  $r0 = ((Get-Process runsc -ErrorAction SilentlyContinue) | ForEach-Object { $_.TotalProcessorTime.TotalSeconds } | Measure-Object -Sum).Sum
  Start-Sleep 10
  $s4 = Stub-Cpu
  $r1 = ((Get-Process runsc -ErrorAction SilentlyContinue) | ForEach-Object { $_.TotalProcessorTime.TotalSeconds } | Measure-Object -Sum).Sum
  $ca = 0.0; foreach ($k in $ida) { if ($s4.ContainsKey($k) -and $s3.ContainsKey($k)) { $ca += $s4[$k] - $s3[$k] } }
  $cb = 0.0; foreach ($k in $idb) { if ($s4.ContainsKey($k) -and $s3.ContainsKey($k)) { $cb += $s4[$k] - $s3[$k] } }
  $all = 0.0; foreach ($k in $s4.Keys) { if ($s3.ContainsKey($k)) { $all += $s4[$k] - $s3[$k] } }
  $wa = (& $podman exec wl-jw-a cat /sys/fs/cgroup/cpu.weight 2>&1 | Out-String).Trim(); $wb = (& $podman exec wl-jw-b cat /sys/fs/cgroup/cpu.weight 2>&1 | Out-String).Trim()
  $null = Wait-Until 60 { (@('wl-jw-a', 'wl-jw-b') | ForEach-Object { (& $podman inspect --format '{{.State.Status}}' $_ 2>&1 | Out-String).Trim() }) -notcontains 'running' }
  $la = [regex]::Match((& $podman logs wl-jw-a 2>&1 | Out-String), 'WORK (\d+)').Groups[1].Value; $lb = [regex]::Match((& $podman logs wl-jw-b 2>&1 | Out-String), 'WORK (\d+)').Groups[1].Value
  & $podman rm -f wl-jw-a wl-jw-b *> $null
  Skip "jw-engine-$name" ("both running, 10 s: A {0:N2} cores ({1} stubs, cpu.weight {2}), B {3:N2} cores ({4} stubs, cpu.weight {5}), A/B {6:N2}; all stubs {7:N2} cores, runsc.exe {8:N2} cores; work A {9} B {10} (A runs 6 s alone)" -f ($ca / 10), $ida.Count, $wa, ($cb / 10), $idb.Count, $wb, ($ca / [math]::Max($cb, 0.01)), ($all / 10), (($r1 - $r0) / 10), $la, $lb)
  Start-Sleep 3
}
function Sh([int]$n) { @($alp, 'sh', '-c', "for i in `$(seq $n); do (while :; do :; done) & done; sleep 30") }
function Py([int]$n) { @($py, 'sh', '-c', "echo $cpuB64 | base64 -d >/tmp/p.py && exec python -u /tmp/p.py $n 30") }
$cpu2B64 = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes(((Get-Content -Raw "$PSScriptRoot\..\oom\cpuwork2.py") -replace "`r", '')))
function Py2([int]$n) { @($py, 'sh', '-c', "echo $cpu2B64 | base64 -d >/tmp/p.py && exec python -u /tmp/p.py $n 30") }
Pair 'py2-cpu0-noshares' @('--cpuset-cpus', '0') @('--cpuset-cpus', '0') (Py2 2)
Pair 'py2-cpu0-400-800' @('--cpuset-cpus', '0', '--cpu-shares', '400') @('--cpuset-cpus', '0', '--cpu-shares', '800') (Py2 2)
Pair 'py2-all-400-800' @('--cpu-shares', '400') @('--cpu-shares', '800') (Py2 8)
Pair 'py-all-400-800' @('--cpu-shares', '400') @('--cpu-shares', '800') (Py 8)
Pair 'sh-cpu0-noshares' @('--cpuset-cpus', '0') @('--cpuset-cpus', '0') (Sh 2)
Pair 'sh-cpu0-400-800' @('--cpuset-cpus', '0', '--cpu-shares', '400') @('--cpuset-cpus', '0', '--cpu-shares', '800') (Sh 2)
Pair 'sh-all-400-800' @('--cpu-shares', '400') @('--cpu-shares', '800') (Sh 8)
