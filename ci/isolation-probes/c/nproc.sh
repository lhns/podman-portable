# busybox sh dies at the first failed fork, so the sleepers start from a subshell and the counting uses builtins only.
R start 1
( for i in $(seq 40); do sleep 30 & done ) 2>/dev/null
n=0
for f in /proc/[0-9]*/comm; do [ -r "$f" ] || continue; read -r c < "$f"; [ "$c" = sleep ] && n=$((n+1)); done
R n $n
