#!/usr/bin/env bash
# The Linux twin of aw.ps1 (claude only), as a fresh unprivileged user: agent-workspace's run-agent.sh on podman-portable's
# docker shim. One line per result in $OUT/aw.txt, as aw.ps1 writes them. Env: EXE (the launcher), OUT, AW_REF.
set -u
: "${EXE:?}" "${OUT:?}" "${AW_REF:?}"
mkdir -p "$OUT"
cd "$HOME" || exit 1  # sudo -u keeps the runner's folder, which this user cannot enter
rec() { local d; d=$(echo "$3" | tr -s '\n\t ' ' ' | cut -c1-400); echo "AW $1 $2 $d" | tee -a "$OUT/aw.txt"; }
check() { if [ "$2" = 0 ]; then rec PASS "$1" "$3"; else rec FAIL "$1" "$3"; fi; }
tl() { echo "$1" | grep -v '^\s*$' | tail -n "${2:-4}" | tr '\n' '|'; }
"$EXE" install >/dev/null
export PATH=$HOME/.local/bin:$PATH
root=$HOME/aw; aw=$root/agent-workspace
mkdir -p "$root"
"$EXE" start --share "$root"; check engine-start $? "start --share $root"
git clone -q https://github.com/lhns/agent-workspace "$aw" && git -C "$aw" checkout -q "$AW_REF"
rec INFO agent-workspace "$(git -C "$aw" rev-parse HEAD) $(command -v docker)"
cp "$aw/.env.example" "$aw/.env"; echo "# ci" >>"$aw/.env"
cd "$aw" || exit 1
agent() { local t0=$SECONDS o rc; o=$(./run-agent.sh --workdir "$aw" "$@" </dev/null 2>&1); rc=$?; echo "$o" >&2; secs=$((SECONDS - t0)); out=$o; return $rc; }

o=$(docker info -f '{{.OSType}}' 2>/dev/null); rec INFO docker-info-ostype "stdout '$o'"
agent --harness claude --exec bash tests/smoke.sh claude "$aw"; check smoke-claude $? "$secs s: $(tl "$out")"
agent --harness claude --exec git status; rc=$?; echo "$out" | grep -qE 'On branch|HEAD detached' || rc=1; check git-status-claude $rc "$(tl "$out" 2)"
# ADR 29 there: the container user takes the host uid, so the agent's files belong to the user.
agent --harness claude --exec touch owned; rc=$?
[ "$(stat -c %u owned 2>/dev/null)" = "$(id -u)" ] || rc=1
check files-belong-to-user $rc "owner $(stat -c %u:%g owned 2>/dev/null), user $(id -u):$(id -g): $(tl "$out" 2)"
echo hello | ./run-agent.sh --workdir "$aw" --harness claude --exec cat >"$OUT/stdin.log" 2>&1; rc=$?
grep -q '^hello$' "$OUT/stdin.log" || rc=1; check stdin-pipe $rc "$(tl "$(cat "$OUT/stdin.log")" 2)"
for i in 1 2 3; do agent --harness claude --exec true; check "launch-warm-$i" $? ""; rec INFO "TIME warm-$i" "$secs s"; done
"$EXE" stop
agent --harness claude --exec true; check launch-after-stop $? "$(tl "$out" 2)"; rec INFO "TIME cold-engine-autostart" "$secs s"
"$EXE" stop
