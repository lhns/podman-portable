# Probe for ADR 0038's owner picks (branch adr-memory-limit only, removed after): a workload of its own that uses oom's scripts.
$oomDir = "$PSScriptRoot\..\oom"; $py = 'docker.io/library/python:3.12-slim'; $alp = 'docker.io/library/alpine:3.20'
$null = (Pull $py) -and (Pull $alp)
# 1. Does a Windows job with a CPU hard cap on the stub processes cap a container's compute, and what do runsc.exe and the
#    stubs use meanwhile? 2. Where does host commit go after a container read a 2 GB file, or allocated 2 GB, and exited?
$cpuB64 = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes(((Get-Content -Raw "$oomDir\cpuwork.py") -replace "`r", '')))
$nvcpu = [Environment]::ProcessorCount
Add-Type -TypeDefinition @'
using System; using System.Runtime.InteropServices;
public static class CapJob {
  [StructLayout(LayoutKind.Sequential)] public struct RATE { public uint ControlFlags; public uint Value; }
  [DllImport("kernel32.dll", SetLastError = true)] static extern IntPtr CreateJobObject(IntPtr a, IntPtr n);
  [DllImport("kernel32.dll", SetLastError = true)] static extern bool SetInformationJobObject(IntPtr j, int c, ref RATE i, uint l);
  [DllImport("kernel32.dll", SetLastError = true)] static extern bool AssignProcessToJobObject(IntPtr j, IntPtr p);
  [DllImport("kernel32.dll", SetLastError = true)] static extern IntPtr OpenProcess(uint a, bool i, int pid);
  [DllImport("kernel32.dll", SetLastError = true)] static extern bool CloseHandle(IntPtr h);
  public static string Make(uint rate, out IntPtr job) {
    job = CreateJobObject(IntPtr.Zero, IntPtr.Zero);
    if (job == IntPtr.Zero) return "create " + Marshal.GetLastWin32Error();
    var r = new RATE(); r.ControlFlags = 0x1 | 0x4; r.Value = rate;   // ENABLE | HARD_CAP
    if (!SetInformationJobObject(job, 15, ref r, 8)) return "rate " + Marshal.GetLastWin32Error();
    return "ok";
  }
  public static string Assign(IntPtr job, int pid) {
    var h = OpenProcess(0x0101, false, pid);
    if (h == IntPtr.Zero) return "open " + Marshal.GetLastWin32Error();
    var ok = AssignProcessToJobObject(job, h); var e = Marshal.GetLastWin32Error(); CloseHandle(h);
    return ok ? "ok" : "assign " + e;
  }
}
'@
function Get-Stubs { @(Get-Process -ErrorAction SilentlyContinue | Where-Object { $_.ProcessName -like 'winstub-*' }) }
function Cpu-Of($ps) { ($ps | ForEach-Object { try { $_.TotalProcessorTime.TotalSeconds } catch { 0 } } | Measure-Object -Sum).Sum }

# One run: $procs busy processes for 12 s in a container; with $rate > 0 every stub is put in a hard-capped job (polled every
# 100 ms, since each fork gets a new stub). Stub CPU is summed over the stubs seen alive (exited ones are lost: the loop
# processes exit only at the end).
function Run-Cap([int]$procs, [uint32]$rate) {
  $job = [IntPtr]::Zero; $mk = 'none'
  if ($rate -gt 0) { $mk = [CapJob]::Make($rate, [ref]$job) }
  & $podman rm -f wl-cap *> $null
  $cpuStub = @{}; $assigned = @{}; $fails = @()
  $r0 = Cpu-Of (Get-Process runsc -ErrorAction SilentlyContinue)
  $s0 = @{}; foreach ($s in Get-Stubs) { try { $s0[$s.Id] = $s.TotalProcessorTime.TotalSeconds } catch {} }
  & $podman run -d --name wl-cap $py sh -c "echo $cpuB64 | base64 -d >/tmp/p.py && exec python -u /tmp/p.py $procs 12" *> $null
  $sw = [Diagnostics.Stopwatch]::StartNew()
  while ($sw.Elapsed.TotalSeconds -lt 40) {
    foreach ($s in Get-Stubs) {
      try { $cpuStub[$s.Id] = $s.TotalProcessorTime.TotalSeconds } catch {}
      if ($rate -gt 0 -and -not $assigned.ContainsKey($s.Id)) {
        $a = [CapJob]::Assign($job, $s.Id); $assigned[$s.Id] = $a; if ($a -ne 'ok') { $fails += "$($s.Id):$a" }
      }
    }
    $st = (& $podman inspect --format '{{.State.Status}}' wl-cap 2>&1 | Out-String).Trim()
    if ($st -eq 'exited') { break }
    Start-Sleep -Milliseconds 100
  }
  $wall = $sw.Elapsed.TotalSeconds
  $r1 = Cpu-Of (Get-Process runsc -ErrorAction SilentlyContinue)
  $stubCpu = 0.0; foreach ($k in $cpuStub.Keys) { $stubCpu += $cpuStub[$k] - $(if ($s0.ContainsKey($k)) { $s0[$k] } else { 0 }) }
  $work = [regex]::Match((& $podman logs wl-cap 2>&1 | Out-String), 'WORK (\d+)').Groups[1].Value
  & $podman rm -f wl-cap *> $null
  $up = Wait-Until 30 { & $podman info *> $null; $LASTEXITCODE -eq 0 }
  "procs=$procs rate=$rate job=$mk work=$work wall=$([math]::Round($wall,1))s stubCPU=$([math]::Round($stubCpu,2))s (busy 12 s -> $([math]::Round($stubCpu/12,2)) cores) runscCPU=$([math]::Round($r1-$r0,2))s assigned=$(@($assigned.Values | Where-Object { $_ -eq 'ok' }).Count) fails=[$($fails -join ' ')] engine=$up"
}
foreach ($procs in 1, 4) {
  $free = Run-Cap $procs 0
  Skip "jp-free-$procs" $free
  foreach ($cores in 0.5, 1.5) {
    $rate = [uint32][math]::Round($cores / $nvcpu * 10000)
    Skip "jp-cap-$procs-$cores" "want $cores cores: $(Run-Cap $procs $rate)"
  }
}

# --- 2. host commit after a container ends (0, 15, 60, 120 s), file page cache against anonymous memory
function Get-CommitMb { $o = Get-CimInstance Win32_OperatingSystem; [math]::Round(([double]$o.TotalVirtualMemorySize - $o.FreeVirtualMemory) / 1024, 0) }
function Get-RunscMb { $p = @(Get-Process runsc -ErrorAction SilentlyContinue); "ws $([int](($p | Measure-Object WorkingSet64 -Sum).Sum / 1MB)) priv $([int](($p | Measure-Object PrivateMemorySize64 -Sum).Sum / 1MB))" }
function Trace-After([string]$name, [string[]]$runArgs) {
  Start-Sleep 30
  $c0 = Get-CommitMb
  $o = (& $podman run --rm @runArgs 2>&1 | Out-String).Trim()
  $pts = @("end:$(Get-CommitMb)")
  $t = [Diagnostics.Stopwatch]::StartNew()
  foreach ($at in 15, 60, 120) { while ($t.Elapsed.TotalSeconds -lt $at) { Start-Sleep 1 }; $pts += "${at}s:$(Get-CommitMb)" }
  Skip "jp-commit-$name" "host commit before $c0 MB; after: $($pts -join ' ') MB; runsc $(Get-RunscMb); out [$o]"
}
& $podman volume rm -f wl-pc *> $null
Trace-After 'file-write-read' @('-v', 'wl-pc:/d', $alp, 'sh', '-c', 'dd if=/dev/zero of=/d/f bs=1M count=2048 2>/dev/null; sync; cat /d/f >/dev/null; echo done')
Trace-After 'file-read-again' @('-v', 'wl-pc:/d', $alp, 'sh', '-c', 'cat /d/f >/dev/null; echo done')
& $podman volume rm -f wl-pc *> $null
$ab = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes(((Get-Content -Raw "$oomDir\alloc.py") -replace "`r", '')))
Trace-After 'anon-2g' @($py, 'sh', '-c', "echo $ab | base64 -d >/tmp/a.py && python -u /tmp/a.py 2048 | tail -1")
