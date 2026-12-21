# The engine's state when an acceptance command hit its timeout, taken before the client is killed or anything cleaned up
# (the harness of gvisor-windows calls this script through ACC_TIMEOUT_SNAPSHOT; node ops-acceptance-exec-timeout-snapshot).
# Writes <Out>\exec-timeout-<Tag>.txt (and .stacks.txt from runsc memdump), which the job uploads with its logs. Every part
# is bounded and independent: a wedged engine answers none of the API parts, and that is part of the picture.
param([Parameter(Mandatory)][string]$Out, [string]$Tag = 'x', [string]$Podman = 'podman', [string]$Command = '')
$ErrorActionPreference = 'Continue'
$pre = Join-Path $Out "exec-timeout-$Tag"
$f = "$pre.txt"
$base = "$env:LOCALAPPDATA\podman-portable\instances\default"
function Put([string]$t) { $t | Add-Content $f }
function Bounded([string]$exe, [string[]]$a, [int]$sec) {
  $psi = [Diagnostics.ProcessStartInfo]::new($exe)
  foreach ($x in $a) { $psi.ArgumentList.Add($x) }
  $psi.RedirectStandardOutput = $true; $psi.RedirectStandardError = $true; $psi.UseShellExecute = $false
  $p = [Diagnostics.Process]::Start($psi)
  $so = $p.StandardOutput.ReadToEndAsync(); $se = $p.StandardError.ReadToEndAsync()
  if (-not $p.WaitForExit($sec * 1000)) { try { $p.Kill($true) } catch {}; return [pscustomobject]@{ Rc = 124; Out = 'TIMEOUT' } }
  $p.WaitForExit()
  [pscustomobject]@{ Rc = $p.ExitCode; Out = ($so.Result + $se.Result) }
}
function Api([string]$path) {
  (& curl.exe -s --max-time 20 --unix-socket "$base\sock\podman.sock" "http://d/v6.2.0/libpod/$path" 2>&1 | Out-String).Trim()
}
Set-Content $f "== exec timeout snapshot $Tag at $(Get-Date -Format o); command: $Command"

# 1. Sentry goroutine stacks (needs RUNSC_MEM_DUMP=1 at engine start, set by acceptance.ps1). Started first and in the
# background: it can take long on a wedged Sentry, and the other parts must not wait for it.
$dump = $null
try {
  $eng = Get-Content -Raw "$base\engine.json" | ConvertFrom-Json
  $psi = [Diagnostics.ProcessStartInfo]::new($eng.Runsc)
  foreach ($x in 'memdump', '-stacks', $eng.ID, $pre) { $psi.ArgumentList.Add($x) }
  $psi.RedirectStandardOutput = $true; $psi.RedirectStandardError = $true; $psi.UseShellExecute = $false
  $dump = [Diagnostics.Process]::Start($psi)
  $dumpOut = $dump.StandardOutput.ReadToEndAsync(); $dumpErr = $dump.StandardError.ReadToEndAsync()
} catch { Put "== memdump not started: $_" }

# 2. Host view: the engine's processes and their threads.
try {
  Put "== host processes"
  Get-Process | Where-Object { $_.ProcessName -match '^(runsc|winstub-|podman|conmon)' } | Group-Object ProcessName |
    ForEach-Object { Put ("{0} n={1} threads={2} cpu={3:f1}s" -f $_.Name, $_.Count, (($_.Group | ForEach-Object { $_.Threads.Count } | Measure-Object -Sum).Sum), (($_.Group | ForEach-Object { $_.TotalProcessorTime.TotalSeconds } | Measure-Object -Sum).Sum)) }
  $os = Get-CimInstance Win32_OperatingSystem
  Put ("host memory: free {0:f0} MB, commit {1:f0} MB of {2:f0}" -f ($os.FreePhysicalMemory / 1024), (($os.TotalVirtualMemorySize - $os.FreeVirtualMemory) / 1024), ($os.TotalVirtualMemorySize / 1024))
} catch { Put "== host view failed: $_" }

# 3. Containers and their exec sessions over the API (a container lock held by a stuck exec makes an inspect wait: timed).
try {
  Put "== containers (ps -a)"
  $r = Bounded $Podman @('ps', '-a', '--format', '{{.ID}} {{.Names}} {{.Status}}') 30
  Put "rc $($r.Rc): $($r.Out.Trim())"
  $names = @($r.Out -split "`r?`n" | Where-Object { $_ } | ForEach-Object { ($_ -split ' ')[1] } | Select-Object -First 20)
  foreach ($c in $names) {
    $i = Bounded $Podman @('inspect', '--format', '{{.State.Status}} pid={{.State.Pid}} conmon={{.State.ConmonPid}} {{json .ExecIDs}}', $c) 30
    Put "== $c rc $($i.Rc): $($i.Out.Trim())"
    foreach ($id in [regex]::Matches($i.Out, '[0-9a-f]{64}').Value) { Put "exec ${id}: $(Api "exec/$id/json")" }
  }
} catch { Put "== containers failed: $_" }

# 4. The engine's process table with conmon, catatonit and podman states (engine-snap.sh, run in a --pid host container).
try {
  $b64 = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes(((Get-Content -Raw "$PSScriptRoot\engine-snap.sh") -replace "`r", '')))
  $r = Bounded $Podman @('run', '--rm', '--pid', 'host', '--privileged', 'mirror.gcr.io/library/alpine:3.20', 'sh', '-c', "echo $b64 | base64 -d >/tmp/s.sh && sh /tmp/s.sh") 120
  Put "== engine-snap.sh rc $($r.Rc)`n$($r.Out)"
} catch { Put "== engine-snap failed: $_" }

# 5. The stacks, if they finished in time.
if ($dump) {
  if ($dump.WaitForExit(120000)) { Put "== memdump rc $($dump.ExitCode): $($dumpOut.Result)$($dumpErr.Result)" }
  else { try { $dump.Kill($true) } catch {}; Put "== memdump did not finish in 120 s more (killed)" }
}
Put "== snapshot done at $(Get-Date -Format o); stacks file: $(Test-Path "$pre.stacks.txt")"
Write-Host "exec timeout snapshot: $f"
