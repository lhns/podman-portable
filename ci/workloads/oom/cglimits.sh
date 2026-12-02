# Probe for the memory-limit ADR: the other cgroup limits (cpu, cpuset, pids, io), as files and in effect.
for f in cpu.max cpu.weight cpuset.cpus cpuset.cpus.effective pids.max pids.current io.max io.weight; do
  echo "$f=$(cat /sys/fs/cgroup/$f 2>&1 | tr '\n' ',')"
done
echo "nproc=$(nproc) $(grep Cpus_allowed_list /proc/self/status | tr '\t' ' ')"
# pids: start 50 sleeps in a subshell (a failed fork ends it); count how many started.
( for i in $(seq 50); do sleep 30 & echo "started $i"; done ) > /tmp/p 2>&1
echo "pids: $(grep -c started /tmp/p) of 50 started; last: $(tail -1 /tmp/p); pids.peak=$(cat /sys/fs/cgroup/pids.peak 2>&1)"
pkill sleep 2>/dev/null; sleep 1
# cpu: one busy loop for 5 s wall; CPU time from the shell's cutime+cstime (ticks of 1/100 s) once it is reaped.
timeout 5 sh -c 'while :; do :; done'
set -- $(cut -d' ' -f16,17 /proc/$$/stat)
echo "cpu: busy loop 5 s wall used $(( ($1 + $2) )) ticks (100 = 1 s)"
