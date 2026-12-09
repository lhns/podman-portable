# Runs in the debian image (with SYS_PTRACE): installs strace and gdb, then ptraces small programs; prints parseable markers.
export DEBIAN_FRONTEND=noninteractive
apt-get update >/tmp/apt.log 2>&1 && apt-get install -y --no-install-recommends strace gdb >>/tmp/apt.log 2>&1
echo "APT rc=$?"
tail -n 2 /tmp/apt.log
strace -f -o /tmp/st true
echo "STRACE rc=$? lines=$(wc -l </tmp/st)"
sed 's/^/STRACE-OUT /' /tmp/st | head -n 5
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
