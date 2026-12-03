# Temporary (diag-cache): only the file-cache bound, 5 samples, with where the commit growth is. Dot-sourced by oom/run.ps1.
function Get-CommitMb { $o = Get-CimInstance Win32_OperatingSystem; [math]::Round(([double]$o.TotalVirtualMemorySize - $o.FreeVirtualMemory) / 1024, 0) }
function Get-Stubs { @([Diagnostics.Process]::GetProcesses() | Where-Object { $_.ProcessName -like 'winstub-*' }) }
function Get-Privs { $h = @{}; foreach ($p in [Diagnostics.Process]::GetProcesses()) { try { $k = "$($p.ProcessName)"; $h[$k] = $h[$k] + $p.PrivateMemorySize64 / 1MB } catch {} }; $h }
$fileCmd = 'echo T0 $(date +%s); dd if=/dev/zero of=/d/f bs=1M count=2048 2>/dev/null; echo Tdd $(date +%s); sync; echo Tsync $(date +%s); cat /d/f >/dev/null; echo Tcat $(date +%s); echo done'

$env:RUNSC_FILE_CACHE_MAX = '536870912'
$up = Restart-Engine
Skip cachediag-engine "restart with RUNSC_FILE_CACHE_MAX=512 MB: up=$up"
foreach ($i in 1..5) {
  Start-Sleep 20
  $p0 = Get-Privs
  $c0 = Get-CommitMb; $peak = $c0; $tPeak = 0; $pPeak = $p0
  & $podman rm -f wl-oom-bound *> $null
  & $podman volume rm -f wl-oom-pcb *> $null
  & $podman run -d --name wl-oom-bound -v wl-oom-pcb:/d $alp sh -c $fileCmd *> $null
  $sw = [Diagnostics.Stopwatch]::StartNew(); $st = ''
  while ($sw.Elapsed.TotalSeconds -lt 300) {
    $c = Get-CommitMb
    if ($c -gt $peak) { $peak = $c; $tPeak = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds(); $pPeak = Get-Privs }
    $st = (& $podman inspect --format '{{.State.Status}}' wl-oom-bound 2>&1 | Out-String).Trim()
    if ($st -in 'exited', 'stopped', 'dead') { break }
    Start-Sleep -Milliseconds 500
  }
  $o = ((& $podman logs wl-oom-bound 2>&1 | Out-String) -replace "`r?`n", ' ').Trim()
  $grown = ($pPeak.Keys | ForEach-Object { [pscustomobject]@{ N = $_; D = $pPeak[$_] - $(if ($p0.ContainsKey($_)) { $p0[$_] } else { 0 }) } } | Sort-Object D -Descending | Select-Object -First 4 | ForEach-Object { "$($_.N) +$([int]$_.D)" }) -join ', '
  Skip "cachediag-$i" "commit +$($peak - $c0) MB (before $c0) at unix $tPeak; ended after $([int]$sw.Elapsed.TotalSeconds) s; private growth at the peak: $grown; container [$o]"
  & $podman rm -f wl-oom-bound *> $null
}
& $podman volume rm -f wl-oom-pcb *> $null
Remove-Item Env:RUNSC_FILE_CACHE_MAX -ErrorAction SilentlyContinue
