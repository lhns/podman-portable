# The resource limits of gvisor-windows ADR 0036 with the engine's own config (no --cgroups flag): memory accounting and the
# cases that must not be killed, pids, cpu, blkio. Dot-sourced by oom/run.ps1 (sees $podman, $py, $alp, Run-Sh, Check).
function Run-Py([string]$file, [string[]]$runArgs, [string[]]$pyArgs) {
  $b = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes(((Get-Content -Raw $file) -replace "`r", '')))
  & $podman run --rm @runArgs $py sh -c "echo $b | base64 -d >/tmp/p.py && exec python -u /tmp/p.py $($pyArgs -join ' ')" 2>&1 | Out-String
}
function Get-CommitMb { $o = Get-CimInstance Win32_OperatingSystem; [math]::Round(([double]$o.TotalVirtualMemorySize - $o.FreeVirtualMemory) / 1024, 0) }

# --- memory.current follows what a container allocated (1 GB under a 2 GB limit), and reads fast
$o = Run-Py "$WorkloadDir\cgalloc.py" @('--memory', '2g') @('1024')
$rc = $LASTEXITCODE
$row = [regex]::Matches($o, 'CG 1024 (\d+) ([\d.]+)') | Select-Object -First 1
$cur = if ($row) { [double]$row.Groups[1].Value / 1MB } else { -1 }; $ms = if ($row) { [double]$row.Groups[2].Value } else { -1 }
Check 'memory-current-tracks' ($rc -eq 0 -and $cur -ge 900 -and $cur -le 1400 -and $ms -lt 50) "exit $rc; at 1024 MB allocated memory.current $([math]::Round($cur)) MB, read in $ms ms"

# --- what must not be killed under --memory 256m: a 1 GB file written, copied and read (page cache); a sparse 4 GB mapping
& $podman volume rm -f wl-oom-vol *> $null
$o = Run-Sh $alp "$WorkloadDir\filecopy.sh" @('--memory', '256m', '-v', 'wl-oom-vol:/d')
Check 'memory-file-copy-not-killed' ($LASTEXITCODE -eq 0 -and $o -match 'FILECOPY ok') "exit $LASTEXITCODE; $($o.Trim())"
& $podman volume rm -f wl-oom-vol *> $null
$o = Run-Py "$WorkloadDir\sparse.py" @('--memory', '256m') @()
Check 'memory-sparse-not-killed' ($LASTEXITCODE -eq 0 -and $o -match 'SPARSE ok') "exit $LASTEXITCODE; $($o.Trim())"

# --- podman stats shows a container's memory (512 MB held)
& $podman rm -f wl-oom-stats *> $null
$b64 = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes(((Get-Content -Raw "$WorkloadDir\cgalloc.py") -replace "`r", '')))
& $podman run -d --name wl-oom-stats --memory 1g $py sh -c "echo $b64 | base64 -d >/tmp/p.py && exec python -u /tmp/p.py 512 120" *> $null
$seen = Wait-Until 90 { (& $podman logs wl-oom-stats 2>&1 | Out-String) -match 'CAPREACHED' }
$st = (& $podman stats --no-stream --format '{{.MemUsage}}' wl-oom-stats 2>&1 | Out-String).Trim()
$mb = if ($st -match '^([\d.]+)(MB|MiB|GB|GiB)') { [double]$Matches[1] * $(if ($Matches[2] -like 'G*') { 1024 } else { 1 }) } else { 0 }
Check 'memory-stats' ($seen -and $mb -ge 400) "podman stats MemUsage [$st] with 512 MB held (reached: $seen)"
& $podman rm -f wl-oom-stats *> $null

# --- no charge left behind: /libpod_parent's memory.current after the containers above are gone
$o = Run-Sh $alp "$WorkloadDir\tree.sh" @('-v', '/sys/fs/cgroup:/h:ro')
$pc = if ($o -match 'PARENT (\d+)') { [double]$Matches[1] / 1MB } else { -1 }
Check 'memory-no-leak' ($pc -ge 0 -and $pc -lt 64) "after rm: /libpod_parent memory.current $([math]::Round($pc, 1)) MB [$($o.Trim())]"

# --- pids: --pids-limit 20 stops forks
$o = Run-Sh $alp "$WorkloadDir\pids.sh" @('--pids-limit', '20')
$n = if ($o -match 'PIDS (\d+)') { [int]$Matches[1] } else { -1 }
Check 'pids-limit-enforced' ($n -ge 0 -and $n -lt 20) "$n of 50 background sleeps started with --pids-limit 20; $($o.Trim())"

# --- cpu: --cpus 0.5 caps the work done in 6 s of wall time, with 1 and with 4 processes. The cap is checked in cores of
# work: capped work / the work of one uncapped process (one core), 0.15 to 0.75 (a cap near zero would freeze the container). Four processes need not give four
# cores of work uncapped (hyperthreads), so their uncapped ratio is shown, not checked.
$cores = [int](& $podman run --rm $alp nproc 2>&1 | Out-String).Trim()
$one = [double][regex]::Match((Run-Py "$WorkloadDir\cpuwork.py" @() @('1', '6')), 'WORK (\d+)').Groups[1].Value
foreach ($procs in 1, 4) {
  $free = if ($procs -eq 1) { $one } else { [double][regex]::Match((Run-Py "$WorkloadDir\cpuwork.py" @() @("$procs", '6')), 'WORK (\d+)').Groups[1].Value }
  $capd = [double][regex]::Match((Run-Py "$WorkloadDir\cpuwork.py" @('--cpus', '0.5') @("$procs", '6')), 'WORK (\d+)').Groups[1].Value
  $used = if ($one -gt 0) { $capd / $one } else { -1 }
  Check "cpu-limit-$procs" ($one -gt 0 -and $used -ge 0.15 -and $used -le 0.75) "--cpus 0.5 with $procs processes did $([math]::Round($used, 3)) cores of work (one process uncapped = 1 core; want 0.15 to 0.75); uncapped $procs processes did $([math]::Round($free / [math]::Max($one, 1), 2)) cores; $cores vCPUs"
}

# --- blkio: --blkio-weight starts (stored, not enforced); device limits are refused by Podman (no block devices)
$o = (& $podman run --rm --blkio-weight 300 $alp echo ok 2>&1 | Out-String).Trim()
Check 'blkio-weight-starts' ($o -match 'ok$') "podman run --blkio-weight 300 -> [$o]"

# --- not a check: host commit after a container read a 2 GB file (page cache is not charged to the container)
$c0 = Get-CommitMb
& $podman volume rm -f wl-oom-pc *> $null
$o = (& $podman run --rm -v wl-oom-pc:/d $alp sh -c 'dd if=/dev/zero of=/d/f bs=1M count=2048 2>/dev/null; cat /d/f > /dev/null; echo done' 2>&1 | Out-String).Trim()
$c1 = Get-CommitMb
& $podman volume rm -f wl-oom-pc *> $null
Skip 'page-cache-commit' "host commit $c0 -> $c1 MB after a container wrote and read a 2 GB file on a volume [$o]"
