# Probe (branch adr-memory-limit only): do Windows job CPU weights split CPU between two busy groups on this host?
# Plain Windows processes, no engine. Each variant runs two groups of busy PowerShell loops for 10 s, both groups on the
# same CPUs, and prints the CPU time of each group. gvisor-windows ADR 0038, node sentry-cpu-limit-job-objects.
$ErrorActionPreference = 'Stop'
Add-Type -TypeDefinition @'
using System; using System.Runtime.InteropServices;
public static class JW {
  [StructLayout(LayoutKind.Sequential)] public struct RATE { public uint Flags; public uint Value; }
  [StructLayout(LayoutKind.Sequential)] public struct BASIC { public long a, b; public uint LimitFlags; public UIntPtr MinWS, MaxWS; public uint ActiveProcessLimit; public UIntPtr Affinity; public uint PriorityClass, SchedulingClass; }
  [DllImport("kernel32.dll", SetLastError = true)] static extern IntPtr CreateJobObject(IntPtr a, IntPtr n);
  [DllImport("kernel32.dll", SetLastError = true)] static extern bool SetInformationJobObject(IntPtr j, int c, ref RATE i, uint l);
  [DllImport("kernel32.dll", SetLastError = true)] static extern bool SetInformationJobObject(IntPtr j, int c, ref BASIC i, uint l);
  [DllImport("kernel32.dll", SetLastError = true)] static extern bool QueryInformationJobObject(IntPtr j, int c, out RATE i, uint l, IntPtr r);
  [DllImport("kernel32.dll", SetLastError = true)] static extern bool AssignProcessToJobObject(IntPtr j, IntPtr p);
  [DllImport("kernel32.dll", SetLastError = true)] static extern IntPtr OpenProcess(uint a, bool i, int pid);
  public static IntPtr Make() { var j = CreateJobObject(IntPtr.Zero, IntPtr.Zero); if (j == IntPtr.Zero) throw new Exception("create " + Marshal.GetLastWin32Error()); return j; }
  public static string Rate(IntPtr j, uint flags, uint value) {
    var r = new RATE(); r.Flags = flags; r.Value = value;
    if (!SetInformationJobObject(j, 15, ref r, 8)) return "set " + Marshal.GetLastWin32Error();
    RATE q; if (!QueryInformationJobObject(j, 15, out q, 8, IntPtr.Zero)) return "query " + Marshal.GetLastWin32Error();
    return string.Format("flags {0:x} value {1:x}", q.Flags, q.Value);
  }
  public static string Affinity(IntPtr j, ulong mask) {
    var b = new BASIC(); b.LimitFlags = 0x10; b.Affinity = (UIntPtr)mask;
    return SetInformationJobObject(j, 2, ref b, (uint)Marshal.SizeOf(typeof(BASIC))) ? "ok" : "affinity " + Marshal.GetLastWin32Error();
  }
  public static string Assign(IntPtr j, int pid) {
    var h = OpenProcess(0x1FFFFF, false, pid);
    if (h == IntPtr.Zero) return "open " + Marshal.GetLastWin32Error();
    return AssignProcessToJobObject(j, h) ? "ok" : "assign " + Marshal.GetLastWin32Error();
  }
}
'@
$ENABLE = 0x1; $WEIGHT = 0x2; $HARD = 0x4; $MINMAX = 0x10
function MinMax([uint32]$min, [uint32]$max) { [uint32](($max -shl 16) -bor $min) }   # MinRate low word, MaxRate high word

$os = Get-CimInstance Win32_OperatingSystem; $cs = Get-CimInstance Win32_ComputerSystem
"host: $($os.Caption) $($os.Version), $($cs.Model), $([Environment]::ProcessorCount) logical CPUs, hypervisor $($cs.HypervisorPresent)"
$q = Get-ItemProperty 'HKLM:\SYSTEM\CurrentControlSet\Control\Session Manager\Quota System' -ErrorAction SilentlyContinue
"Quota System: $(if ($q) { ($q.PSObject.Properties | Where-Object Name -notlike 'PS*' | ForEach-Object { "$($_.Name)=$($_.Value)" }) -join ' ' } else { 'absent' })"
$pri = Get-ItemProperty 'HKLM:\SYSTEM\CurrentControlSet\Control\PriorityControl' -ErrorAction SilentlyContinue
"PriorityControl: Win32PrioritySeparation=$($pri.Win32PrioritySeparation)"

# One run: $n busy loops per group; $setup gets the two groups' process lists and returns a note. Affinity $mask (0 = all).
function Run([string]$name, [int]$n, [uint64]$mask, [scriptblock]$setup) {
  $g = @(@(), @())
  foreach ($k in 0, 1) { $g[$k] = @(1..$n | ForEach-Object { Start-Process powershell -ArgumentList '-NoProfile', '-Command', 'while ($true) {}' -PassThru -WindowStyle Hidden }) }
  if ($mask -ne 0) { foreach ($p in $g[0] + $g[1]) { $p.ProcessorAffinity = [IntPtr][int64]$mask } }
  $note = & $setup $g[0] $g[1]
  $t0 = foreach ($k in 0, 1) { ($g[$k] | ForEach-Object { $_.Refresh(); $_.TotalProcessorTime.TotalSeconds } | Measure-Object -Sum).Sum }
  Start-Sleep 10
  $t1 = foreach ($k in 0, 1) { ($g[$k] | ForEach-Object { $_.Refresh(); $_.TotalProcessorTime.TotalSeconds } | Measure-Object -Sum).Sum }
  foreach ($p in $g[0] + $g[1]) { try { $p.Kill() } catch {} }
  $a = $t1[0] - $t0[0]; $b = $t1[1] - $t0[1]
  "{0}: group A {1:N2} s, group B {2:N2} s, A/B {3:N2}; {4}" -f $name, $a, $b, ($a / [math]::Max($b, 0.01)), $note
  Start-Sleep 2
}
function Into($j, $ps) { ($ps | ForEach-Object { [JW]::Assign($j, $_.Id) }) -join ',' }

foreach ($cfg in @(@{ n = 2; mask = 1; label = 'one CPU' }, @{ n = 8; mask = 0; label = 'all CPUs' })) {
  $n = $cfg.n; $m = [uint64]$cfg.mask; $l = $cfg.label
  Run "$l, no jobs" $n $m { param($a, $b) 'baseline' }
  Run "$l, top-level jobs, hard cap A 10% of the machine" $n $m { param($a, $b)
    $ja = [JW]::Make(); $r = [JW]::Rate($ja, $ENABLE -bor $HARD, 1000); "A: $r $(Into $ja $a)" }
  Run "$l, top-level jobs, weights A 2 B 8" $n $m { param($a, $b)
    $ja = [JW]::Make(); $jb = [JW]::Make()
    "A: $([JW]::Rate($ja, $ENABLE -bor $WEIGHT, 2)) $(Into $ja $a); B: $([JW]::Rate($jb, $ENABLE -bor $WEIGHT, 8)) $(Into $jb $b)" }
  Run "$l, parent (no rate) with child weights A 2 B 8" $n $m { param($a, $b)
    $p = [JW]::Make(); $ja = [JW]::Make(); $jb = [JW]::Make()
    $x = "parent: $(Into $p ($a + $b))"
    "$x; A: $([JW]::Rate($ja, $ENABLE -bor $WEIGHT, 2)) $(Into $ja $a); B: $([JW]::Rate($jb, $ENABLE -bor $WEIGHT, 8)) $(Into $jb $b)" }
  Run "$l, parent weight 5 with child weights A 2 B 8" $n $m { param($a, $b)
    $p = [JW]::Make(); $px = [JW]::Rate($p, $ENABLE -bor $WEIGHT, 5); $ja = [JW]::Make(); $jb = [JW]::Make()
    $x = "parent: $px $(Into $p ($a + $b))"
    "$x; A: $([JW]::Rate($ja, $ENABLE -bor $WEIGHT, 2)) $(Into $ja $a); B: $([JW]::Rate($jb, $ENABLE -bor $WEIGHT, 8)) $(Into $jb $b)" }
  Run "$l, top-level jobs, weights set before assignment are the same; weights A 1 B 9" $n $m { param($a, $b)
    $ja = [JW]::Make(); $jb = [JW]::Make(); $ra = [JW]::Rate($ja, $ENABLE -bor $WEIGHT, 1); $rb = [JW]::Rate($jb, $ENABLE -bor $WEIGHT, 9)
    "A: $ra $(Into $ja $a); B: $rb $(Into $jb $b)" }
  Run "$l, top-level jobs, min/max A min 5% B min 20% of the machine" $n $m { param($a, $b)
    $ja = [JW]::Make(); $jb = [JW]::Make()
    "A: $([JW]::Rate($ja, $ENABLE -bor $MINMAX, (MinMax 500 10000))) $(Into $ja $a); B: $([JW]::Rate($jb, $ENABLE -bor $MINMAX, (MinMax 2000 10000))) $(Into $jb $b)" }
  Run "$l, job affinity instead of process affinity, weights A 2 B 8" $n 0 { param($a, $b)
    $ja = [JW]::Make(); $jb = [JW]::Make()
    $aff = if ($m -ne 0) { "aff $([JW]::Affinity($ja, $m)) $([JW]::Affinity($jb, $m))" } else { 'all' }
    "A: $([JW]::Rate($ja, $ENABLE -bor $WEIGHT, 2)) $(Into $ja $a); B: $([JW]::Rate($jb, $ENABLE -bor $WEIGHT, 8)) $(Into $jb $b); $aff" }
}
