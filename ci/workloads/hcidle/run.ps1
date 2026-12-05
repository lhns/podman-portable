# Idle CPU cost of the healthcheck loop's reconcile (ADR 0017): engine CPU with the reconcile on and off, with no container
# and with 3 running health-checked containers. Report-only; the check fails when the reconcile costs more than 1 % of a core.
# The engine's CPU is the CPU time of a job object this script puts itself in before it restarts the engine: runsc.exe and
# every stub it starts inherit the job, whose accounting keeps the time of processes that ended (a podman ps lives < 1 s).
Add-Type -TypeDefinition @'
using System; using System.Runtime.InteropServices;
public static class JobAcct {
  [StructLayout(LayoutKind.Sequential)] struct Basic { public long User, Kernel, PUser, PKernel; public uint Faults, Total, Active, Terminated; }
  [DllImport("kernel32.dll", SetLastError = true)] static extern IntPtr CreateJobObject(IntPtr a, string n);
  [DllImport("kernel32.dll", SetLastError = true)] static extern bool AssignProcessToJobObject(IntPtr j, IntPtr p);
  [DllImport("kernel32.dll")] static extern IntPtr GetCurrentProcess();
  [DllImport("kernel32.dll", SetLastError = true)] static extern bool QueryInformationJobObject(IntPtr j, int c, out Basic b, int l, IntPtr r);
  static IntPtr job;
  public static bool Init() { job = CreateJobObject(IntPtr.Zero, null); return job != IntPtr.Zero && AssignProcessToJobObject(job, GetCurrentProcess()); }
  static Basic Q() { Basic b; QueryInformationJobObject(job, 1, out b, Marshal.SizeOf(typeof(Basic)), IntPtr.Zero); return b; }
  public static double Seconds() { var b = Q(); return (b.User + b.Kernel) / 1e7; }
  public static string Procs() { var b = Q(); return b.Active + " active, " + b.Total + " started"; }
}
'@
$alp = 'mirror.gcr.io/library/alpine:3.20'
if (-not [JobAcct]::Init()) { Check 'job' $false 'could not put the script in a job object'; return }
if (-not (Restart-Engine)) { Check 'engine-restart' $false 'the engine does not answer in 120 s'; return }
Log "job after the engine restart: $([JobAcct]::Procs())"
& $podman pull -q $alp *> $null
$W = 120
function Set-Reconcile([bool]$on) {
  $c = if ($on) { 'rm -f /x/.reconcile-off' } else { 'touch /x/.reconcile-off' }
  & $podman run --rm -v /run/podman-healthcheck:/x $alp sh -c $c *> $null
}
function Measure-Cores {
  Start-Sleep 15  # the toggle container and its podman calls settle
  $a = [JobAcct]::Seconds(); $sw = [Diagnostics.Stopwatch]::StartNew()
  Start-Sleep $W
  ([JobAcct]::Seconds() - $a) / $sw.Elapsed.TotalSeconds
}
foreach ($set in 'no-container', '3-healthchecked') {
  if ($set -eq '3-healthchecked') {
    foreach ($i in 1..3) { & $podman run -d --name "hci$i" --health-cmd true --health-interval 30s $alp sleep 100000 *> $null }
  }
  $r = @{ $true = @(); $false = @() }
  foreach ($round in 1, 2) {
    foreach ($on in $false, $true) { Set-Reconcile $on; $c = Measure-Cores; $r[$on] += $c; Log "$set reconcile $(if ($on) { 'on' } else { 'off' }): $([math]::Round($c, 4)) cores ($([JobAcct]::Procs()))" }
  }
  $off = ($r[$false] | Measure-Object -Average).Average; $onv = ($r[$true] | Measure-Object -Average).Average
  $d = $onv - $off
  Check "reconcile-idle-$set" ($d -le 0.01) ("engine CPU over $W s windows, reconcile off: {0} cores, on: {1} cores, difference {2} cores (limit 0.01)" -f `
    (($r[$false] | ForEach-Object { [math]::Round($_, 4) }) -join ' / '), (($r[$true] | ForEach-Object { [math]::Round($_, 4) }) -join ' / '), [math]::Round($d, 4))
}
Set-Reconcile $true
& $podman rm -f -t 0 hci1 hci2 hci3 *> $null
