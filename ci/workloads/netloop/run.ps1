# Regression gate of gw:net-network-create-netlink-dump: a network that had a container left its bridge (one link,
# address and route) behind, and after about 71 networks every network create failed with "route ip+net: netlinkrib:
# invalid argument" (the Sentry's link dump ignored IFLA_MASTER, and a dump went out as one datagram that Go's
# NetlinkRIB cut). NET_ITER cycles (default 150) of network create, run --network, network rm; after each, the engine
# namespace's interface, link, address and route counts (from a --network host container) go to $Out/net.txt. Gated:
# every cycle succeeds and the counts at the end equal those at the start.
$Gated = @('network-cycles', 'network-counts-flat')
$Iter = if ($env:NET_ITER) { [int]$env:NET_ITER } else { 150 }
$img = 'mirror.gcr.io/library/alpine:3.20'
$probe = 'echo dev=$(($(wc -l < /proc/net/dev) - 2)) link=$(ip -o link 2>&1 | wc -l) addr=$(ip -o addr 2>&1 | wc -l) route=$(($(wc -l < /proc/net/route) - 1))'
# The counts line, or '' when the probe failed (two failed probes must not read as flat counts).
function Counts { $r = Invoke-Timed 60 @('run', '--rm', '--network', 'host', $img, 'sh', '-c', $probe); if ($r.Rc -eq 0 -and $r.Out -match 'dev=\d+ link=\d+ addr=\d+ route=\d+') { $Matches[0] } else { '' } }

if (-not (Pull $img)) { return }
$f = Join-Path $Out 'net.txt'
$before = Counts
"before: $before" | Set-Content $f
$broke = ''
for ($i = 1; $i -le $Iter -and -not $broke; $i++) {
  $n = "wlnet$i"
  $c = Invoke-Timed 60 @('network', 'create', $n)
  if ($c.Rc -ne 0) { $broke = "create $i`: $($c.Out)"; break }
  $r = Invoke-Timed 120 @('run', '--rm', '--network', $n, $img, 'true')
  $d = Invoke-Timed 60 @('network', 'rm', $n)
  if ($r.Rc -ne 0) { $broke = "run $i`: $($r.Out)" } elseif ($d.Rc -ne 0) { $broke = "rm $i`: $($d.Out)" }
  "$i run=$($r.Rc) rm=$($d.Rc) $(if ($i % 10 -eq 0) { Counts })" | Add-Content $f
}
$after = Counts
"after: $after" | Add-Content $f
Result 'network-cycles' (-not $broke) $(if ($broke) { "failed at $broke" } else { "$Iter cycles of create, run --network, rm" })
Result 'network-counts-flat' ($before -and $before -eq $after) "before [$before], after [$after]"
foreach ($n in @(& $podman network ls --format '{{.Name}}') -like 'wlnet*') { & $podman network rm -f $n *> $null }
