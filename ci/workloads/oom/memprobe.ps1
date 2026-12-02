# Probe for the memory-limit ADR (branch adr-memory-limit only; dot-sourced at the end of oom/run.ps1, so it sees $podman,
# $py, $alp, Run-Sh, Get-Runsc and Get-FreeMb). Records facts as SKIP lines "mp-*" and the full outputs in memprobe.txt.
# 1. Does `podman run --cgroups=enabled` start containers in this engine, with and without --memory / --memory-swap?
# 2. What do memory.max / memory.current / memory.events read inside, and how close is memory.current to what was allocated?
# 3. podman stats with and without cgroups; the cpu, cpuset, pids and io limits (accepted? in effect?). 4. Does a Windows Job object memory limit on runsc.exe cap container memory?
$mp = "$Out\memprobe.txt"
function Note([string]$name, [string]$text) { "== $name`n$text" | Add-Content $mp; Skip "mp-$name" $text }
function Get-CommitMb { $o = Get-CimInstance Win32_OperatingSystem; [math]::Round(([double]$o.TotalVirtualMemorySize - $o.FreeVirtualMemory) / 1024, 0) }
function Run-Py([string]$file, [string[]]$runArgs, [string[]]$pyArgs) {
  $b = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes(((Get-Content -Raw $file) -replace "`r", '')))
  & $podman run @runArgs $py sh -c "echo $b | base64 -d >/tmp/p.py && exec python -u /tmp/p.py $($pyArgs -join ' ')" 2>&1 | Out-String
}

$info = (& $podman info --format '{{.Host.CgroupsVersion}} manager={{.Host.CgroupManager}} controllers={{.Host.CgroupControllers}}' 2>&1 | Out-String).Trim()
Note 'podman-info' $info

# --- 1/2: the container's view, per variant
$variants = [ordered]@{
  'default'            = @()
  'default-memory'     = @('--memory', '256m')
  'enabled'            = @('--cgroups=enabled')
  'enabled-memory'     = @('--cgroups=enabled', '--memory', '256m')
  'enabled-memswap'    = @('--cgroups=enabled', '--memory', '256m', '--memory-swap', '256m')
  'enabled-memswap-1'  = @('--cgroups=enabled', '--memory', '256m', '--memory-swap', '-1')
  'enabled-tmpfs'      = @('--cgroups=enabled', '--memory', '1g', '--tmpfs', '/t:size=1g')
}
foreach ($k in $variants.Keys) {
  $o = Run-Sh $alp "$WorkloadDir\cgdump.sh" $variants[$k]
  Note "view-$k" "exit $LASTEXITCODE; $($o.Trim())"
}

# --- 1c: the other limits cgroups = "disabled" turns off (cpu, cpuset, pids, io)
$lim = @('--pids-limit', '20', '--cpus', '0.5', '--cpu-shares', '512', '--cpuset-cpus', '0')
$limits = [ordered]@{
  'limits-none'          = @('--cgroups=enabled')
  'limits-default'       = $lim
  'limits-enabled'       = @('--cgroups=enabled') + $lim
  'blkio-default'        = @('--blkio-weight', '300', '--device-write-bps', '/dev/null:1mb')
  'blkio-enabled'        = @('--cgroups=enabled', '--blkio-weight', '300')
  'blkio-enabled-device' = @('--cgroups=enabled', '--device-write-bps', '/dev/null:1mb')
}
foreach ($k in $limits.Keys) {
  $o = Run-Sh $alp "$WorkloadDir\cglimits.sh" $limits[$k]
  Note $k "exit $LASTEXITCODE; $($o.Trim())"
}

# --- 1b: the engine's tree while a limited container runs; podman stats with and without cgroups
& $podman rm -f wl-mp-on wl-mp-off *> $null
$b64 = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes(((Get-Content -Raw "$WorkloadDir\cgalloc.py") -replace "`r", '')))
foreach ($c in @(@('wl-mp-on', '--cgroups=enabled', '--memory', '1g'), @('wl-mp-off'))) {
  $o = & $podman run -d --name $c[0] @($c | Select-Object -Skip 1) $py sh -c "echo $b64 | base64 -d >/tmp/p.py && exec python -u /tmp/p.py 512 90" 2>&1 | Out-String
  Note "start-$($c[0])" "exit $LASTEXITCODE; $($o.Trim())"
}
Start-Sleep 25
$o = Run-Sh $alp "$WorkloadDir\cgtree.sh" @('-v', '/sys/fs/cgroup:/h:ro')
Note 'engine-tree' "exit $LASTEXITCODE; $($o.Trim())"
foreach ($n in 'wl-mp-on', 'wl-mp-off') {
  $o = & $podman stats --no-stream --format '{{.Name}} mem={{.MemUsage}} perc={{.MemPerc}} cpu={{.CPUPerc}} pids={{.PIDs}}' $n 2>&1 | Out-String
  Note "stats-$n" "exit $LASTEXITCODE; $($o.Trim()); log tail: $(((& $podman logs --tail 2 $n 2>&1) -join ' / '))"
}
& $podman rm -f wl-mp-on wl-mp-off *> $null

# --- 2b: memory.current against what was allocated, up to 4 GB, with a 256 MB limit set (not enforced today)
$free0 = Get-FreeMb; $commit0 = Get-CommitMb
$t = [Diagnostics.Stopwatch]::StartNew()
$o = Run-Py "$WorkloadDir\cgalloc.py" @('--rm', '--cgroups=enabled', '--memory', '256m') @('4096')
$secs = [int]$t.Elapsed.TotalSeconds; $rc = $LASTEXITCODE
$o | Set-Content "$Out\memprobe-cgalloc.log"
$rows = [regex]::Matches($o, 'CG (\d+) (\S+) ([\d.]+)') | ForEach-Object { "$($_.Groups[1].Value)MB:cur=$($_.Groups[2].Value),read=$($_.Groups[3].Value)ms" }
$pick = @($rows | Where-Object { $_ -match '^(0|256|512|1024|2048|3072|4096)MB:' })
Note 'cgalloc' "exit $rc after $secs s; host free before $free0 MB; host commit before $commit0 MB; $($pick -join ' '); $((($o -split "`n") | Where-Object { $_ -match '^FILE|CAPREACHED|MEMORYERROR' }) -join ' / ')"

# --- 4: a Job object memory limit on runsc.exe (last: it may take the engine down)
Add-Type -TypeDefinition @'
using System; using System.Runtime.InteropServices;
public static class JobProbe {
  [StructLayout(LayoutKind.Sequential)] public struct BASIC { public long PerProcessUserTimeLimit, PerJobUserTimeLimit; public uint LimitFlags; public UIntPtr MinimumWorkingSetSize, MaximumWorkingSetSize; public uint ActiveProcessLimit; public UIntPtr Affinity; public uint PriorityClass, SchedulingClass; }
  [StructLayout(LayoutKind.Sequential)] public struct IOC { public ulong a, b, c, d, e, f; }
  [StructLayout(LayoutKind.Sequential)] public struct EXT { public BASIC Basic; public IOC Io; public UIntPtr ProcessMemoryLimit, JobMemoryLimit, PeakProcessMemoryUsed, PeakJobMemoryUsed; }
  [DllImport("kernel32.dll", SetLastError = true, CharSet = CharSet.Unicode)] static extern IntPtr CreateJobObject(IntPtr a, string n);
  [DllImport("kernel32.dll", SetLastError = true)] static extern bool SetInformationJobObject(IntPtr j, int c, ref EXT i, uint l);
  [DllImport("kernel32.dll", SetLastError = true)] static extern bool QueryInformationJobObject(IntPtr j, int c, out EXT i, uint l, IntPtr r);
  [DllImport("kernel32.dll", SetLastError = true)] static extern bool AssignProcessToJobObject(IntPtr j, IntPtr p);
  [DllImport("kernel32.dll", SetLastError = true)] static extern IntPtr OpenProcess(uint a, bool i, int pid);
  public static IntPtr Job;
  public static string Create(ulong limit) {
    Job = CreateJobObject(IntPtr.Zero, null);
    if (Job == IntPtr.Zero) return "CreateJobObject error " + Marshal.GetLastWin32Error();
    var e = new EXT(); e.Basic.LimitFlags = 0x200; e.JobMemoryLimit = (UIntPtr)limit;
    if (!SetInformationJobObject(Job, 9, ref e, (uint)Marshal.SizeOf(typeof(EXT)))) return "SetInformationJobObject error " + Marshal.GetLastWin32Error();
    return "ok";
  }
  public static string Assign(int pid) {
    var h = OpenProcess(0x0101, false, pid);
    if (h == IntPtr.Zero) return "OpenProcess error " + Marshal.GetLastWin32Error();
    return AssignProcessToJobObject(Job, h) ? "ok" : "Assign error " + Marshal.GetLastWin32Error();
  }
  public static string Peak() {
    EXT e;
    if (!QueryInformationJobObject(Job, 9, out e, (uint)Marshal.SizeOf(typeof(EXT)), IntPtr.Zero)) return "Query error " + Marshal.GetLastWin32Error();
    return "peak job memory " + ((ulong)e.PeakJobMemoryUsed >> 20) + " MB";
  }
}
'@
$r0 = Get-Runsc
$limitMb = [int]$r0.Priv + 1536
$cr = [JobProbe]::Create([uint64]$limitMb * 1MB)
$as = @(Get-Process runsc -ErrorAction SilentlyContinue | ForEach-Object { "$($_.Id):$([JobProbe]::Assign($_.Id))" }) -join ' '
Note 'job-setup' "runsc private $($r0.Priv) MB, working set $($r0.Ws) MB; job limit $limitMb MB; create $cr; assign $as"
if ($cr -eq 'ok') {
  $free0 = Get-FreeMb; $commit0 = Get-CommitMb
  $t = [Diagnostics.Stopwatch]::StartNew()
  $o = Run-Py "$WorkloadDir\alloc.py" @('--rm') @('4096')
  $rc = $LASTEXITCODE; $secs = [int]$t.Elapsed.TotalSeconds
  $free1 = Get-FreeMb; $commit1 = Get-CommitMb; $r1 = Get-Runsc
  $allocs = [regex]::Matches($o, 'ALLOC (\d+)') | ForEach-Object { [int]$_.Groups[1].Value }
  $peak = if ($allocs) { ($allocs | Measure-Object -Maximum).Maximum } else { 0 }
  $tail = (($o -split "`n") | Where-Object { $_.Trim() } | Select-Object -Last 3) -join ' / '
  $up = Wait-Until 60 { & $podman info *> $null; $LASTEXITCODE -eq 0 }
  Note 'job-alloc' "container exit $rc after $secs s, peak ALLOC $peak MB (limit $limitMb MB on runsc); $([JobProbe]::Peak()); host free $free0 -> $free1 MB, commit $commit0 -> $commit1 MB (after the container ended); runsc private now $($r1.Priv) MB, processes $(@(Get-Process runsc -ErrorAction SilentlyContinue).Count); engine answers: $up; tail: $tail"
}
