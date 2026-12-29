# Helpers of stubload and stubstorm (dot-sourced): bounded clients, the host view, the engine's answer time.
function Run-Bounded([string]$exe, [string[]]$a, [int]$sec) {
  $psi = [Diagnostics.ProcessStartInfo]::new($exe)
  foreach ($x in $a) { $psi.ArgumentList.Add($x) }
  $psi.RedirectStandardOutput = $true; $psi.RedirectStandardError = $true; $psi.UseShellExecute = $false
  $t = Get-Date
  $p = [Diagnostics.Process]::Start($psi)
  $so = $p.StandardOutput.ReadToEndAsync(); $se = $p.StandardError.ReadToEndAsync()
  if (-not $p.WaitForExit($sec * 1000)) { try { $p.Kill() } catch {}; return [pscustomobject]@{ Rc = 124; Out = 'TIMEOUT'; Secs = $sec } }
  $p.WaitForExit()
  [pscustomobject]@{ Rc = $p.ExitCode; Out = ($so.Result + $se.Result); Secs = [math]::Round(((Get-Date) - $t).TotalSeconds, 2) }
}

# CPU per image over 10 s (user/kernel), threads of the stubs and runsc by state/wait reason, memory.
# A client started without waiting (output redirected, read by the caller).
function Start-Client([string]$exe, [string[]]$a) {
  $psi = [Diagnostics.ProcessStartInfo]::new($exe)
  foreach ($x in $a) { $psi.ArgumentList.Add($x) }
  $psi.RedirectStandardOutput = $true; $psi.RedirectStandardError = $true; $psi.UseShellExecute = $false
  [Diagnostics.Process]::Start($psi)
}

function Host-View([string]$tag) {
  $a = @{}; foreach ($p in Get-Process) { $a[$p.Id] = @($p.UserProcessorTime.TotalSeconds, $p.PrivilegedProcessorTime.TotalSeconds) }
  $t0 = Get-Date
  Start-Sleep 10
  $sec = ((Get-Date) - $t0).TotalSeconds
  $procs = Get-Process
  $rows = $procs | Group-Object { if ($_.ProcessName -like 'winstub-*') { 'winstub' } else { $_.ProcessName } } | ForEach-Object {
    $u = 0.0; $k = 0.0
    foreach ($p in $_.Group) { if ($a.ContainsKey($p.Id)) { $u += $p.UserProcessorTime.TotalSeconds - $a[$p.Id][0]; $k += $p.PrivilegedProcessorTime.TotalSeconds - $a[$p.Id][1] } }
    [pscustomobject]@{ Name = $_.Name; N = $_.Count; U = $u / $sec; K = $k / $sec }
  } | Sort-Object { $_.U + $_.K } -Descending | Select-Object -First 6
  Log "host $tag cpu (cores user+kernel): $(($rows | ForEach-Object { '{0} n={1} {2:f2}+{3:f2}' -f $_.Name, $_.N, $_.U, $_.K }) -join '; ')"
  foreach ($g in 'winstub', 'runsc') {
    $th = @($procs | Where-Object { if ($g -eq 'winstub') { $_.ProcessName -like 'winstub-*' } else { $_.ProcessName -eq 'runsc' } } | ForEach-Object { try { $_.Threads } catch {} })
    $states = $th | Group-Object { if ("$($_.ThreadState)" -eq 'Wait') { "Wait/$($_.WaitReason)" } else { "$($_.ThreadState)" } } | Sort-Object Count -Descending | ForEach-Object { "$($_.Name)=$($_.Count)" }
    Log "host $tag $g threads $($th.Count): $($states -join ' ')"
  }
  $os = Get-CimInstance Win32_OperatingSystem
  Log ("host $tag memory: free {0:f0} MB, commit {1:f0} MB of {2:f0}" -f ($os.FreePhysicalMemory / 1024), (($os.TotalVirtualMemorySize - $os.FreeVirtualMemory) / 1024), ($os.TotalVirtualMemorySize / 1024))
  $stub = $rows | Where-Object Name -eq 'winstub'; $rs = $rows | Where-Object Name -eq 'runsc'
  $su = if ($stub) { $stub.U + $stub.K } else { 0 }; $ru = if ($rs) { $rs.U + $rs.K } else { 0 }
  if ($su -gt 3 -and $ru -lt 0.5) { $script:Starved++; Log "STARVED at $tag" }
}

# How fast the engine answers: podman info, and an exec in the holder.
function Probe([string]$tag, [string]$ctr = 'sl-hold') {
  $r = Run-Bounded $podman @('info', '--format', '{{.Host.Arch}}') 120
  $e = Run-Bounded $podman @('exec', $ctr, 'true') 120
  $n = Run-Bounded $podman @('exec', $ctr, 'sh', '-c', 'ls -d /proc/[0-9]* | wc -l') 120
  Log "probe ${tag}: info rc $($r.Rc) $($r.Secs) s, exec rc $($e.Rc) $($e.Secs) s, processes in the holder $($n.Out.Trim())"
  if ($r.Rc -ne 0) { $script:Wedged = $true; Log "WEDGED at $tag" }
  [pscustomobject]@{ Info = $r.Secs; Exec = $e.Secs }
}

# A wedged engine: the launcher's stop, bounded, else its processes (this user's own) killed, so run.ps1's end check
# starts a new one.
function Stop-Wedged {
  $r = Run-Bounded $Exe @('stop') 120
  Log "stop of the wedged engine: rc $($r.Rc)"
  if ($r.Rc -ne 0) { Get-Process | Where-Object { $_.ProcessName -match '^(runsc|winstub-)' } | ForEach-Object { Stop-Process -Id $_.Id -Force -ErrorAction SilentlyContinue } }
}

# Host commit and free memory, one line.
function Mem-Line([string]$tag) {
  $os = Get-CimInstance Win32_OperatingSystem
  Log ("mem $tag`: free {0:f0} MB, commit {1:f0} MB of {2:f0}" -f ($os.FreePhysicalMemory / 1024), (($os.TotalVirtualMemorySize - $os.FreeVirtualMemory) / 1024), ($os.TotalVirtualMemorySize / 1024))
}

# The busiest stub threads with their context and the vDSO count they poll (hotthreads.ps1), in a child process so its
# native calls cannot take this script down.
function Host-Threads([string]$tag) {
  $r = Run-Bounded 'C:\Program Files\PowerShell\7\pwsh.exe' @('-NoProfile', '-File', (Join-Path $PSScriptRoot 'hotthreads.ps1'), '-Tag', $tag) 240
  $odd = 0
  foreach ($l in ($r.Out -split "`r?`n" | Where-Object { $_ })) {
    Log $l
    # A hot thread (at least 1 s of user CPU in the 10 s) whose polled vDSO count is odd and the same in both reads: a
    # parameter write held open. A sequence count is small; a large odd value at [rcx] is some other word the thread
    # last addressed (cleanstorm 52557790939: 0x4d7860f10663b49 in a thread with 16 ms of CPU).
    if ($l -match 'user (\d+) ms .*\[rcx\] 0x([0-9a-f]+) then 0x([0-9a-f]+)' -and [int64]$Matches[1] -ge 1000 -and $Matches[2] -eq $Matches[3] -and $Matches[2].Length -le 10 -and ([Convert]::ToInt64($Matches[2], 16) % 2) -eq 1) { $odd++ }
  }
  if ($r.Rc -ne 0) { Log "threads ${tag}: hotthreads.ps1 exit $($r.Rc)" }
  Log "threads ${tag}: $odd hot threads polling an odd, unchanged vDSO count"
  $odd
}

# Commit and its limit every 5 s to $Out\mem-samples.txt, from a separate process started now (it outlives a stall of
# this script's own probes).
function Start-MemSampler {
  $f = Join-Path $Out 'mem-samples.txt'
  $cmd = "while (`$true) { `$o = Get-CimInstance Win32_OperatingSystem; '{0:HH:mm:ss} free {1:f0} MB commit {2:f0} of {3:f0} MB runsc {4}' -f (Get-Date), (`$o.FreePhysicalMemory / 1024), ((`$o.TotalVirtualMemorySize - `$o.FreeVirtualMemory) / 1024), (`$o.TotalVirtualMemorySize / 1024), (@(Get-Process runsc -ErrorAction SilentlyContinue).Count) | Add-Content '$f'; Start-Sleep 5 }"
  Start-Process 'C:\Program Files\PowerShell\7\pwsh.exe' -ArgumentList '-NoProfile', '-Command', $cmd -WindowStyle Hidden -PassThru
}

# What a stall is: memory (runsc gone, out of commit in its log, or commit within 5 % of the limit) or livelock (stubs
# over 3 cores of CPU while runsc gets under 0.5, commit below that). Logs the class and returns it.
function Stall-Class([string]$tag) {
  $os = Get-CimInstance Win32_OperatingSystem
  $used = ($os.TotalVirtualMemorySize - $os.FreeVirtualMemory) / 1024; $lim = $os.TotalVirtualMemorySize / 1024
  $alive = @(Get-Process runsc -ErrorAction SilentlyContinue).Count -gt 0
  $log = Get-ChildItem "$env:LOCALAPPDATA\podman-portable\instances\default\logs\*.err" -ErrorAction SilentlyContinue | Sort-Object LastWriteTime | Select-Object -Last 1
  $oom = $log -and (Select-String -Path $log.FullName -Pattern 'errno=1455|fatal error: out of memory' -Quiet)
  $cpu = @{}; foreach ($p in Get-Process | Where-Object { $_.ProcessName -match '^(runsc|winstub-)' }) { $cpu[$p.Id] = $p.TotalProcessorTime.TotalSeconds }
  Start-Sleep 5
  $st = 0.0; $rs = 0.0
  foreach ($p in Get-Process | Where-Object { $_.ProcessName -match '^(runsc|winstub-)' }) { if ($cpu.ContainsKey($p.Id)) { $d = ($p.TotalProcessorTime.TotalSeconds - $cpu[$p.Id]) / 5; if ($p.ProcessName -eq 'runsc') { $rs += $d } else { $st += $d } } }
  $cls = if (-not $alive -or $oom -or $used -gt 0.95 * $lim) { 'memory' } elseif ($st -gt 3 -and $rs -lt 0.5) { 'livelock' } else { 'other' }
  # The CPU picture of a livelock, whatever the class: the hot threads are then probed too (a stall at the memory edge
  # can be either).
  $script:LivelockCpu = $st -gt 3 -and $rs -lt 0.5
  Log ("stall {0}: {1} (runsc alive {2}, out of commit in its log {3}, commit {4:f0} of {5:f0} MB, stubs {6:f2} cores, runsc {7:f2})" -f $tag, $cls, $alive, [bool]$oom, $used, $lim, $st, $rs)
  $cls
}

# What runsc and the stubs commit (commitmap.ps1), in a child process.
function Commit-Map([string]$tag) {
  $r = Run-Bounded 'C:\Program Files\PowerShell\7\pwsh.exe' @('-NoProfile', '-File', (Join-Path $PSScriptRoot 'commitmap.ps1'), '-Tag', $tag) 300
  foreach ($l in ($r.Out -split "`r?`n" | Where-Object { $_ })) { Log $l }
  if ($r.Rc -ne 0) { Log "commit ${tag}: commitmap.ps1 exit $($r.Rc)" }
}
