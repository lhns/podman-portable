# Probe (branch adr-memory-limit only, removed after): job CPU weights on plain Windows processes (the engine idles meanwhile).
& $podman stop --all *> $null  # nothing should run during the host probe
$o = & pwsh -NoProfile -File "$PSScriptRoot\probe.ps1" 2>&1 | Out-String
$o | Set-Content "$Out\jobweight.txt"
foreach ($l in ($o -split "`r?`n" | Where-Object { $_.Trim() })) { Skip 'jw' $l }

# --- the same question inside the engine: two containers with --cpu-shares, stub CPU per container (A's stubs are those that
# appear in the 4 s after A starts, B's those after B starts), measured while both run.
$alp = 'docker.io/library/alpine:3.20'; $py = 'docker.io/library/python:3.12-slim'
$null = (Pull $alp) -and (Pull $py)
$cpuB64 = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes(((Get-Content -Raw "$PSScriptRoot\..\oom\cpuwork.py") -replace "`r", '')))
function Stub-Cpu { $h = @{}; foreach ($s in @(Get-Process -ErrorAction SilentlyContinue | Where-Object { $_.ProcessName -like 'winstub-*' })) { try { $h[$s.Id] = $s.TotalProcessorTime.TotalSeconds } catch {} }; $h }
function Pair([string]$name, [string[]]$a, [string[]]$b, [string[]]$cmd) {
  & $podman rm -f wl-jw-a wl-jw-b *> $null
  $s0 = Stub-Cpu
  & $podman run -d --name wl-jw-a @a @cmd *> $null
  Start-Sleep 4
  $s1 = Stub-Cpu
  & $podman run -d --name wl-jw-b @b @cmd *> $null
  Start-Sleep 4
  $s2 = Stub-Cpu
  $ida = @($s1.Keys | Where-Object { -not $s0.ContainsKey($_) }); $idb = @($s2.Keys | Where-Object { -not $s1.ContainsKey($_) })
  $r0 = ((Get-Process runsc -ErrorAction SilentlyContinue) | ForEach-Object { $_.TotalProcessorTime.TotalSeconds } | Measure-Object -Sum).Sum
  Start-Sleep 10
  $s3 = Stub-Cpu
  $r1 = ((Get-Process runsc -ErrorAction SilentlyContinue) | ForEach-Object { $_.TotalProcessorTime.TotalSeconds } | Measure-Object -Sum).Sum
  $ca = 0.0; foreach ($k in $ida) { if ($s3.ContainsKey($k)) { $ca += $s3[$k] - $s2[$k] } }
  $cb = 0.0; foreach ($k in $idb) { if ($s3.ContainsKey($k)) { $cb += $s3[$k] - $s2[$k] } }
  $wa = (& $podman exec wl-jw-a cat /sys/fs/cgroup/cpu.weight 2>&1 | Out-String).Trim(); $wb = (& $podman exec wl-jw-b cat /sys/fs/cgroup/cpu.weight 2>&1 | Out-String).Trim()
  & $podman rm -f wl-jw-a wl-jw-b *> $null
  Skip "jw-engine-$name" ("A {0:N2} cores ({1} stubs, cpu.weight {2}), B {3:N2} cores ({4} stubs, cpu.weight {5}), A/B {6:N2}; runsc.exe {7:N2} cores" -f ($ca / 10), $ida.Count, $wa, ($cb / 10), $idb.Count, $wb, ($ca / [math]::Max($cb, 0.01)), (($r1 - $r0) / 10))
  Start-Sleep 3
}
function Sh([int]$n) { @($alp, 'sh', '-c', "for i in `$(seq $n); do (while :; do :; done) & done; sleep 40") }
function Py([int]$n) { @($py, 'sh', '-c', "echo $cpuB64 | base64 -d >/tmp/p.py && exec python -u /tmp/p.py $n 40") }
Pair 'sh-cpu0-noshares' @('--cpuset-cpus', '0') @('--cpuset-cpus', '0') (Sh 2)
Pair 'sh-cpu0-400-800' @('--cpuset-cpus', '0', '--cpu-shares', '400') @('--cpuset-cpus', '0', '--cpu-shares', '800') (Sh 2)
Pair 'sh-cpu0-200-1800' @('--cpuset-cpus', '0', '--cpu-shares', '200') @('--cpuset-cpus', '0', '--cpu-shares', '1800') (Sh 2)
Pair 'sh-all-400-800' @('--cpu-shares', '400') @('--cpu-shares', '800') (Sh 8)
Pair 'py-cpu0-400-800' @('--cpuset-cpus', '0', '--cpu-shares', '400') @('--cpuset-cpus', '0', '--cpu-shares', '800') (Py 2)
Pair 'py-all-400-800' @('--cpu-shares', '400') @('--cpu-shares', '800') (Py 8)
