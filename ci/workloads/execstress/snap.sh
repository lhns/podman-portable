# Run with --pid host --privileged in the engine when an exec or attach hangs: the engine's process table, and for every
# conmon, its children, the processes in state Z or D, and catatonit/podman: status (signal masks), each thread's stat,
# the fds and the signalfd masks. Shell builtins and busybox only.
echo "== processes: pid ppid pgrp state utime stime threads comm | cmdline"
for d in /proc/[0-9]*; do
  l=$(cat "$d/stat" 2>/dev/null) || continue
  p=${d#/proc/}
  c=${l#*(}; c=${c%%)*}; r=${l##*) }
  set -- $r
  # fields after comm: 1 state 2 ppid 3 pgrp ... 12 utime 13 stime ... 18 num_threads
  st=$1 pp=$2 pg=$3; shift 11; ut=$1 stt=$2; shift 6; th=$1
  cl=$(tr '\0' ' ' < "$d/cmdline" 2>/dev/null | cut -c1-400)
  echo "$p $pp $pg $st $ut $stt $th $c | $cl"
  echo "$p $pp $st $c" >> /tmp/ps.txt
done
want=""
while read -r p pp st c; do
  case "$c" in conmon|catatonit|podman|crun|runc) want="$want $p" ;; esac
  case "$st" in Z|D) want="$want $p" ;; esac
done < /tmp/ps.txt
# children of conmons
for cp in $(awk '$4 == "conmon" {print $1}' /tmp/ps.txt); do
  want="$want $(awk -v c="$cp" '$2 == c {print $1}' /tmp/ps.txt)"
done
for p in $(echo $want | tr ' ' '\n' | sort -un); do
  d=/proc/$p
  [ -d "$d" ] || continue
  echo "== pid $p: $(tr '\0' ' ' < $d/cmdline 2>/dev/null | cut -c1-600)"
  grep -E '^(Name|State|Tgid|PPid|Threads|SigQ|SigPnd|ShdPnd|SigBlk|SigIgn|SigCgt)' $d/status 2>/dev/null | tr '\t' ' ' | tr '\n' ';'
  echo
  for t in $d/task/*; do echo "  task ${t##*/}: $(cut -d' ' -f3,14,15,39 $t/stat 2>/dev/null) blk=$(grep SigBlk $t/status 2>/dev/null | tr -d '\t')"; done
  for f in $d/fd/*; do
    tgt=$(readlink "$f" 2>/dev/null)
    extra=""
    case "$tgt" in *signalfd*) extra=" $(grep sigmask $d/fdinfo/${f##*/} 2>/dev/null)" ;; esac
    echo "  fd ${f##*/} -> $tgt$extra"
  done
done
echo "SNAP END"
