# Host commit of guest processes, run as a child process of the workload: for runsc, its private bytes; for the stubs,
# private bytes on average and, for a sample of them, the committed bytes by region type (VirtualQueryEx: private,
# mapped, image) and the largest committed regions (base, size, type, protection), so it shows what a stub commits.
param([string]$Tag = '', [int]$Sample = 3)
Add-Type -TypeDefinition @'
using System; using System.Runtime.InteropServices; using System.Collections.Generic;
public static class CM {
  [StructLayout(LayoutKind.Sequential)] public struct MBI { public long Base, AllocBase; public uint AllocProtect, Pad1; public long Size; public uint State, Protect, Type, Pad2; }
  [DllImport("kernel32.dll", SetLastError=true)] static extern IntPtr OpenProcess(uint a, bool i, uint id);
  [DllImport("kernel32.dll", SetLastError=true)] static extern IntPtr VirtualQueryEx(IntPtr p, IntPtr a, out MBI m, IntPtr l);
  [DllImport("kernel32.dll")] static extern bool CloseHandle(IntPtr h);
  public static string Map(uint pid) {
    IntPtr p = OpenProcess(0x0400 | 0x0010, false, pid);
    if (p == IntPtr.Zero) return "open-err" + Marshal.GetLastWin32Error();
    long priv = 0, mapped = 0, image = 0; var big = new List<MBI>(); long a = 0; int n = 0;
    try {
      MBI m;
      while (a < 0x7FFFFFFF0000L && VirtualQueryEx(p, new IntPtr(a), out m, new IntPtr(Marshal.SizeOf(typeof(MBI)))) != IntPtr.Zero) {
        if (m.State == 0x1000) { // MEM_COMMIT
          if (m.Type == 0x20000) priv += m.Size; else if (m.Type == 0x40000) mapped += m.Size; else if (m.Type == 0x1000000) image += m.Size;
          big.Add(m);
        }
        long next = m.Base + m.Size; if (next <= a) break; a = next; n++;
      }
    } finally { CloseHandle(p); }
    big.Sort((x, y) => y.Size.CompareTo(x.Size));
    var s = string.Format("committed private {0:f2} MB, mapped {1:f2} MB, image {2:f2} MB ({3} regions); largest:", priv / 1048576.0, mapped / 1048576.0, image / 1048576.0, n);
    for (int i = 0; i < Math.Min(8, big.Count); i++) s += string.Format(" 0x{0:x}+{1}K/{2}/0x{3:x}", big[i].Base, big[i].Size / 1024, big[i].Type == 0x20000 ? "priv" : big[i].Type == 0x40000 ? "map" : "img", big[i].Protect);
    return s;
  }
}
'@
$st = @(Get-Process | Where-Object { $_.ProcessName -like 'winstub-*' })
$rs = Get-Process runsc -ErrorAction SilentlyContinue | Select-Object -First 1
$avg = if ($st.Count) { ($st | Measure-Object PrivateMemorySize64 -Average).Average / 1MB } else { 0 }
$pt = if ($st.Count) { ($st | Measure-Object PagedSystemMemorySize64 -Average).Average / 1KB } else { 0 }
"commit ${Tag}: runsc private $([int]($rs.PrivateMemorySize64 / 1MB)) MB; $($st.Count) stubs, private $([math]::Round($avg, 2)) MB each on average (paged system $([int]$pt) KB each)"
foreach ($p in $st | Sort-Object PrivateMemorySize64 -Descending | Select-Object -First $Sample) { "commit ${Tag}: stub $($p.Id) private $([math]::Round($p.PrivateMemorySize64 / 1MB, 2)) MB: $([CM]::Map([uint32]$p.Id))" }
foreach ($p in $st | Sort-Object PrivateMemorySize64 | Select-Object -First 1) { "commit ${Tag}: smallest stub $($p.Id) private $([math]::Round($p.PrivateMemorySize64 / 1MB, 2)) MB: $([CM]::Map([uint32]$p.Id))" }
