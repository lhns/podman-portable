# The 10 busiest stub threads over 10 s, run as a child process of the workload (its native calls cannot take the
# workload down): pid, tid, user/kernel ms, base/current priority, state, and from the thread's context rip, rcx, rbp,
# rdi, r11; then the 8 bytes at rcx read twice 2 s apart and the return address at rbp+8. In the vDSO's clock loop rcx
# is the parameter page, so the two reads are its sequence count (odd and constant: a write never ended; even and
# moving: frequent updates; even and constant: a caller that reads the clock in a tight loop, not a retry), and r11 the
# count the loop saved. Also the priority classes of runsc and the stubs.
param([string]$Tag = '')
Add-Type -TypeDefinition @'
using System; using System.Runtime.InteropServices;
public static class Hot {
  [DllImport("kernel32.dll", SetLastError=true)] static extern IntPtr OpenThread(uint a, bool i, uint id);
  [DllImport("kernel32.dll", SetLastError=true)] static extern IntPtr OpenProcess(uint a, bool i, uint id);
  [DllImport("kernel32.dll", SetLastError=true)] static extern uint SuspendThread(IntPtr h);
  [DllImport("kernel32.dll", SetLastError=true)] static extern uint ResumeThread(IntPtr h);
  [DllImport("kernel32.dll", SetLastError=true)] static extern bool GetThreadContext(IntPtr h, IntPtr c);
  [DllImport("kernel32.dll", SetLastError=true)] static extern bool ReadProcessMemory(IntPtr p, IntPtr a, byte[] b, IntPtr n, out IntPtr r);
  [DllImport("kernel32.dll", SetLastError=true)] static extern bool CloseHandle(IntPtr h);
  // rip rcx rbp rdi r11, or null.
  public static long[] Ctx(uint tid) {
    IntPtr h = OpenThread(0x0002 | 0x0008, false, tid);
    if (h == IntPtr.Zero) return null;
    IntPtr raw = Marshal.AllocHGlobal(4096);
    try {
      IntPtr c = new IntPtr((raw.ToInt64() + 63) & ~63L);
      for (int i = 0; i < 1232; i += 8) Marshal.WriteInt64(c, i, 0);
      Marshal.WriteInt32(c, 0x30, 0x100003); // CONTEXT_AMD64 | CONTROL | INTEGER
      if (SuspendThread(h) == 0xFFFFFFFF) return null;
      bool ok = GetThreadContext(h, c);
      ResumeThread(h);
      if (!ok) return null;
      return new long[] { Marshal.ReadInt64(c, 0xF8), Marshal.ReadInt64(c, 0x80), Marshal.ReadInt64(c, 0xA0), Marshal.ReadInt64(c, 0xB0), Marshal.ReadInt64(c, 0xD0) };
    } finally { Marshal.FreeHGlobal(raw); CloseHandle(h); }
  }
  public static string Read8(uint pid, long addr) {
    IntPtr p = OpenProcess(0x0010, false, pid);
    if (p == IntPtr.Zero) return "open-err" + Marshal.GetLastWin32Error();
    try {
      byte[] b = new byte[8]; IntPtr n;
      if (!ReadProcessMemory(p, new IntPtr(addr), b, new IntPtr(8), out n)) return "read-err" + Marshal.GetLastWin32Error();
      return "0x" + BitConverter.ToInt64(b, 0).ToString("x");
    } finally { CloseHandle(p); }
  }
}
'@
$a = @{}
foreach ($p in Get-Process | Where-Object { $_.ProcessName -like 'winstub-*' }) { foreach ($t in $p.Threads) { try { $a["$($p.Id)/$($t.Id)"] = @($t.UserProcessorTime.TotalMilliseconds, $t.PrivilegedProcessorTime.TotalMilliseconds) } catch {} } }
Start-Sleep 10
$rows = foreach ($p in Get-Process | Where-Object { $_.ProcessName -like 'winstub-*' }) {
  foreach ($t in $p.Threads) {
    $k = "$($p.Id)/$($t.Id)"
    if (-not $a.ContainsKey($k)) { continue }
    try { $u = $t.UserProcessorTime.TotalMilliseconds - $a[$k][0]; $s = $t.PrivilegedProcessorTime.TotalMilliseconds - $a[$k][1] } catch { continue }
    [pscustomobject]@{ Pid = $p.Id; Tid = $t.Id; U = $u; K = $s; Base = $t.BasePriority; Cur = $t.CurrentPriority; State = "$($t.ThreadState)/$($t.WaitReason)" }
  }
}
$hot = @($rows | Sort-Object { $_.U + $_.K } -Descending)
"threads ${Tag}: $(@($hot | Where-Object { $_.U + $_.K -gt 100 }).Count) stub threads over 100 ms of CPU in 10 s, of $($hot.Count)"
foreach ($r in $hot | Select-Object -First 10) {
  $c = [Hot]::Ctx([uint32]$r.Tid)
  if (-not $c) { "threads ${Tag}: pid $($r.Pid) tid $($r.Tid) user $([int]$r.U) ms kernel $([int]$r.K) ms prio $($r.Base)/$($r.Cur) $($r.State) context unreadable"; continue }
  $s1 = [Hot]::Read8([uint32]$r.Pid, $c[1]); Start-Sleep 2; $s2 = [Hot]::Read8([uint32]$r.Pid, $c[1])
  $ret = [Hot]::Read8([uint32]$r.Pid, $c[2] + 8)
  "threads ${Tag}: pid $($r.Pid) tid $($r.Tid) user $([int]$r.U) ms kernel $([int]$r.K) ms prio $($r.Base)/$($r.Cur) $($r.State) rip 0x{0:x} rcx 0x{1:x} rbp 0x{2:x} rdi 0x{3:x} r11 0x{4:x} [rcx] $s1 then $s2 ret $ret" -f $c[0], $c[1], $c[2], $c[3], $c[4]
}
$pc = Get-Process | Where-Object { $_.ProcessName -match '^(runsc|winstub-)' } | Group-Object { "$($_.ProcessName -replace '-.*', '') $($_.PriorityClass)" } | ForEach-Object { "$($_.Name)=$($_.Count)" }
"threads ${Tag}: priority classes $($pc -join ' ')"
