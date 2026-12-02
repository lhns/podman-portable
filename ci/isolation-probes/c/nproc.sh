# Builtins only: with the process limit reached, even a pipe could not fork.
for i in $(seq 40); do sleep 30 & done 2>/dev/null
n=0
for f in /proc/[0-9]*/comm; do read -r c < "$f" 2>/dev/null; [ "$c" = sleep ] && n=$((n+1)); done
R n $n
