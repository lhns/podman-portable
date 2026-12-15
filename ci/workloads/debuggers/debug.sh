# Runs in the debian image (with SYS_PTRACE): installs strace and gdb, then ptraces small programs; prints parseable markers.
export DEBIAN_FRONTEND=noninteractive
apt-get update >/tmp/apt.log 2>&1 && apt-get install -y --no-install-recommends strace gdb >>/tmp/apt.log 2>&1
echo "APT rc=$?"
tail -n 2 /tmp/apt.log
strace -f -o /tmp/st true
echo "STRACE rc=$? lines=$(wc -l </tmp/st)"
sed 's/^/STRACE-OUT /' /tmp/st | head -n 5
# -f across a fork and an exec: the child's syscalls are traced under its own pid
strace -f -e trace=execve,clone,clone3,vfork,wait4,exit_group -o /tmp/st2 sh -c '/bin/echo hi >/dev/null; exit 3'
rc=$?
echo "STRACE-F rc=$rc pids=$(cut -d' ' -f1 /tmp/st2 | sort -u | wc -l) execve=$(grep -c 'execve(' /tmp/st2) exit3=$(grep -c 'exit_group(3)' /tmp/st2)"
sed 's/^/STRACE-F-OUT /' /tmp/st2 | head -n 8
gdb -batch -ex run --args /bin/true >/tmp/gdb.out 2>&1
echo "GDB rc=$? normal=$(grep -c 'exited normally' /tmp/gdb.out)"
tail -n 3 /tmp/gdb.out
# Same without gdb's personality(ADDR_NO_RANDOMIZE) call, in case that is what failed above
gdb -batch -ex 'set disable-randomization off' -ex run --args /bin/true >/tmp/gdb2.out 2>&1
echo "GDB-NORANDOM rc=$? normal=$(grep -c 'exited normally' /tmp/gdb2.out)"
# A breakpoint in libc's write, then a backtrace (extra info)
gdb -batch -ex 'set breakpoint pending on' -ex 'break write' -ex run -ex 'bt 3' -ex kill --args /bin/echo hi >/tmp/gdb3.out 2>&1
echo "GDB-BREAK rc=$? hit=$(grep -c 'Breakpoint 1,' /tmp/gdb3.out)"
tail -n 4 /tmp/gdb3.out
# Break, print, backtrace, single steps (write starts with an %fs load: a patched site in the rewrite modes),
# finish (a breakpoint at the return address; batch mode prints nothing for it) and continue to a normal exit.
gdb -batch -ex 'set breakpoint pending on' -ex 'break write' -ex run -ex 'print $rdi' -ex 'bt 3' \
  -ex 'stepi' -ex 'stepi' -ex 'stepi' -ex 'x/i $pc' -ex 'finish' -ex 'continue' --args /bin/echo hi >/tmp/gdb4.out 2>&1
rc=$?
echo "GDB-STEP rc=$rc hit=$(grep -c 'Breakpoint 1,' /tmp/gdb4.out) print=$(grep -c '^\$1 = 1$' /tmp/gdb4.out) bt=$(grep -c '^#1 ' /tmp/gdb4.out) stepi=$(grep -c '^0x[0-9a-f]* in .*write' /tmp/gdb4.out) normal=$(grep -c 'exited normally' /tmp/gdb4.out) out=$(grep -c '^hi$' /tmp/gdb4.out)"
sed 's/^/GDB-STEP-OUT /' /tmp/gdb4.out | tail -n 20
