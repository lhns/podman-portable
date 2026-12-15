# Debuggers: strace and gdb (ptrace) in the sandbox. The container has SYS_PTRACE and seccomp=unconfined, as a user debugging would.
# Gating: the checks that passed in all three Windows modes in two runs (docs/workloads-hard-apps.md); ptrace since gvisor-windows ADR 0060.
$Gated = @('debuggers-apt', 'debuggers-strace', 'debuggers-strace-f', 'debuggers-gdb-run', 'debuggers-gdb-breakpoint', 'debuggers-gdb-step')
$img = 'docker.io/library/debian:12.15@sha256:1d04200c2ece1d4d75a2a6f8e11ebce7d86a2ae28b34bb2c9cbb3ee9f4953e75'
$ctr = 'wl-debuggers'
function Field($o, [string]$re) { if ($o -match $re) { $Matches[1].Trim() } else { '' } }
if (Pull $img) {
  try {
    & $podman rm -f $ctr *> $null
    $r = Run-ShTimed 300 $img "$WorkloadDir/debug.sh" @('--name', $ctr, '--cap-add', 'SYS_PTRACE', '--security-opt', 'seccomp=unconfined')
    $o = $r.Out
    $o | Set-Content "$Out/debuggers.txt"
    $tail = ($o -split '\r?\n' | Select-Object -Last 6) -join ' / '
    $flags = 'run with --cap-add SYS_PTRACE --security-opt seccomp=unconfined'
    Result 'debuggers-apt' ($o -match 'APT rc=0') "container exit $($r.Rc) in $($r.Secs) s; apt: [$(Field $o 'APT rc=(\d+)')]; $flags$(if ($o -notmatch 'APT rc=0') { "; output tail: [$tail]" })"
    $lines = Field $o 'STRACE rc=\d+ lines=(\d+)'
    Result 'debuggers-strace' ($o -match 'STRACE rc=0 ' -and $lines -and [int]$lines -gt 5) "strace -f -o /tmp/st true: rc $(Field $o 'STRACE rc=(\d+)'), $lines trace lines; $flags$(if ($o -notmatch 'STRACE rc=0 ') { "; container exit $($r.Rc), output tail: [$tail]" })"
    Result 'debuggers-gdb-run' ($o -match 'GDB rc=0 normal=1') "gdb -batch -ex run /bin/true: rc $(Field $o 'GDB rc=(\d+)'), exited-normally lines $(Field $o 'GDB rc=\d+ normal=(\d+)'); without the personality call: rc $(Field $o 'GDB-NORANDOM rc=(\d+)'), normal $(Field $o 'GDB-NORANDOM rc=\d+ normal=(\d+)'); $flags$(if ($o -notmatch 'GDB rc=0 normal=1') { "; container exit $($r.Rc), output tail: [$tail]" })"
    Result 'debuggers-gdb-breakpoint' ($o -match 'GDB-BREAK rc=0 hit=[1-9]') "break write on /bin/echo: rc $(Field $o 'GDB-BREAK rc=(\d+)'), breakpoint hits $(Field $o 'GDB-BREAK rc=\d+ hit=(\d+)'); $flags"
    Result 'debuggers-strace-f' ($o -match 'STRACE-F rc=3 pids=([2-9]|\d\d+) execve=([2-9]|\d\d+) exit3=1') "strace -f of sh running /bin/echo, exit 3: $(Field $o '(STRACE-F rc=[^\r\n]*)'); $flags"
    Result 'debuggers-gdb-step' ($o -match 'GDB-STEP rc=0 hit=[1-9]\d* print=1 bt=[1-9]\d* stepi=([3-9]|\d\d+) normal=1 out=[1-9]') "break write, print `$rdi, bt, 3 stepi, finish, continue on /bin/echo: $(Field $o '(GDB-STEP rc=[^\r\n]*)'); $flags$(if ($o -notmatch 'GDB-STEP rc=0') { "; gdb tail: [$((($o -split '\r?\n') -match '^GDB-STEP-OUT' | Select-Object -Last 6) -join ' / ')]" })"
  } finally {
    & $podman rm -f $ctr *> $null
    Remove-Images @($img)
  }
}
