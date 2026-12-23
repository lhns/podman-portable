# CLI surface sweep (node ci-cli-surface-sweep): Podman features no other workload runs, one small check each, to measure how
# podman-portable's engine differs from stock Podman on Linux. Info only, except the restart checks at the end ($Gated below);
# the detail of each line says what was seen. Modes native/rewrite/rewrite-fxsave (Windows engine), linux (Linux engine),
# stock (the runner's own Podman, run.ps1 uses `podman` for this workload). Results are read into docs/feature-sweep.md.
# Gated (node engine-restart-policy-on-start): restart policies across an engine restart, what podman-restart.service does on Linux.
$Gated = @('restart-always-after-engine-restart', 'restart-unless-stopped-after-engine-restart', 'restart-no-policy-stays-stopped', 'restart-unless-stopped-user-stopped-stays-stopped')
# Gated on the engines (small parity defects, 2026-12-15): startup healthchecks (pp:engine-startup-healthcheck), /dev/fuse
# (pp:engine-win-device-fuse) and start events on a stream (pp:engine-events-dropped). On stock they stay info (the control).
if ($Mode -ne 'stock') { $Gated += 'health-startup-status', 'health-startup-interval', 'device-fuse', 'device-fuse-open', 'events-start-delivered' }
# Gated on the engines (pp:engine-cpu-stat-usage): a capped container's cpu.stat usage_usec is its CPU time within 10 %, not a tick
# sample (gvisor-windows ADR 0065). Stock is the control.
if ($Mode -ne 'stock') { foreach ($p in 1, 2, 4) { foreach ($c in '0.5', '1.5') { $Gated += "cpu-cap-cgroup-$p-$c" } } }
$img = 'docker.io/library/alpine:3.20'
$webImg = 'docker.io/library/busybox:1.36'   # alpine's busybox has no httpd applet
$udpImg = 'docker.io/library/python:3.12-alpine'
$regImg = 'docker.io/library/registry:2'
$htpImg = 'docker.io/library/httpd:2-alpine'
$script:Names = 'sw-rf', 'sw-ra', 'sw-rb', 'sw-ru', 'sw-rn', 'sw-rs', 'sw-cp', 'sw-sig', 'sw-sig0', 'sw-stp', 'sw-hsp', 'sw-hss', 'sw-hst', 'sw-udp', 'sw-web',
  'sw-podweb', 'sw-x', 'sw-log', 'sw-c1', 'sw-reg', 'sw-vol', 'sw-kube-web'

# P keeps the client's whole error when it could not connect (Brief cuts the check's detail; node engine-win-api-hang-after-cp).
function P([int]$sec, [string[]]$a) {
  $r = Invoke-Timed $sec $a
  if ($r.Out -match 'Cannot connect to Podman') { "$(Get-Date -Format o) rc $($r.Rc) after $($r.Secs) s: podman $($a -join ' ')`n$($r.Out)`n" | Add-Content (Join-Path $Out 'client-errors.txt') }
  $r
}
function Brief([string]$s, [int]$n = 150) { $s = ($s -replace '\s+', ' ').Trim(); if ($s.Length -gt $n) { $s.Substring(0, $n) + '...' } else { $s } }
function Out-Of($ok, [string]$detail) { [pscustomobject]@{ Ok = [bool]$ok; Detail = $detail } }
# Sweep <name> { ... }: the block returns Out-Of (ok, detail); an exception is recorded as a failed check. Always info.
function Sweep([string]$name, [scriptblock]$body) {
  Log "check $name"
  try { $r = (& $body) | Select-Object -Last 1; Result $name ([bool]$r.Ok) "$($r.Detail)" }
  catch { Result $name $false "exception: $(Brief "$_")" }
  if ("$($r.Detail)" -match 'Cannot connect to Podman') { Dump-Hung $name }
}
# Once per run: when the engine stops answering, ci/api-hang-probe.ps1 writes what tells a dead host listener from a failed
# relay into the sandbox and from a wedged Sentry, and the goroutine stacks (Windows engine; node engine-win-api-hang-after-cp).
$script:Dumped = $false
function Dump-Hung([string]$after) {
  if ($script:Dumped -or -not $IsWindows -or $Mode -eq 'stock') { return }
  $script:Dumped = $true
  $tag = "hang$(if ($script:SweepRound) { "-r$($script:SweepRound)" })-$after"
  try { & "$PSScriptRoot\..\..\api-hang-probe.ps1" -Out $Out -Tag $tag -Podman $podman -Pipe $Pipe -Command "after check $after" }
  catch { Log "hang probe failed: $_" }
}
function Clean {
  foreach ($n in $script:Names) { & $podman rm -f -t 0 $n *> $null }
  foreach ($p in 'sw-pod', 'sw-kube') { & $podman pod rm -f $p *> $null }
  foreach ($v in 'sw-v', 'sw-v2') { & $podman volume rm -f $v *> $null }
  & $podman secret rm sw-sec *> $null
}
function State([string]$name) { (& $podman inspect --format '{{.State.Status}} exit={{.State.ExitCode}}' $name 2>&1 | Out-String).Trim() }
function Health([string]$name) { (& $podman inspect --format '{{.State.Health.Status}}' $name 2>&1 | Out-String).Trim() }
# Up <url> -> $true when something answers (any status), for the registry that answers 401.
function Answers([string]$url, [int]$sec) { Wait-Until $sec { try { [void](Invoke-WebRequest -UseBasicParsing -TimeoutSec 5 -SkipHttpErrorCheck $url); $true } catch { $false } } }

$kind = if ($Mode -eq 'stock') { 'stock Podman' } elseif ($IsLinux) { 'linux engine' } else { 'windows engine' }
$ver = (& $podman --version 2>&1 | Out-String).Trim()
Log "sweep on $kind, podman $ver"
Skip 'versions' "$kind, podman client/server: $ver"

Pull $img | Out-Null
Pull $webImg | Out-Null
Pull $udpImg | Out-Null
Clean
$tmp = Join-Path $Out 'sweep'
New-Item -ItemType Directory -Force $tmp | Out-Null

# ---------------------------------------------------------------- restart policies, within one engine life
Sweep 'restart-on-failure' {
  $r = P 60 @('run', '-d', '--name', 'sw-rf', '--restart', 'on-failure:3', $img, 'sh', '-c', 'echo run >> /tmp/n; exit 3')
  if ($r.Rc -ne 0) { return Out-Of $false "run exit $($r.Rc): $(Brief $r.Out)" }
  $box = @{ n = '?' }
  Wait-Until 60 { $box.n = (& $podman inspect --format '{{.RestartCount}}' sw-rf 2>&1 | Out-String).Trim(); $box.n -eq '3' } | Out-Null
  Out-Of ($box.n -match '^\d+$' -and [int]$box.n -ge 1) "RestartCount $($box.n) (3 expected), state $(State 'sw-rf')"
}
Sweep 'restart-always' {
  $r = P 60 @('run', '-d', '--name', 'sw-ra', '--restart', 'always', $img, 'sh', '-c', 'exit 0')
  if ($r.Rc -ne 0) { return Out-Of $false "run exit $($r.Rc): $(Brief $r.Out)" }
  $box = @{ n = '?' }
  Wait-Until 40 { $box.n = (& $podman inspect --format '{{.RestartCount}}' sw-ra 2>&1 | Out-String).Trim(); $box.n -match '^\d+$' -and [int]$box.n -ge 2 } | Out-Null
  Out-Of ($box.n -match '^\d+$' -and [int]$box.n -ge 1) "exit-0 container with --restart always: RestartCount $($box.n), state $(State 'sw-ra')"
}

# ---------------------------------------------------------------- secrets
Sweep 'secret-create' {
  $f = Join-Path $tmp 'secret.txt'
  [IO.File]::WriteAllText($f, 'sweep-s3cret')
  $r = P 30 @('secret', 'create', 'sw-sec', $f)
  Remove-Item $f -Force -ErrorAction SilentlyContinue
  $ls = P 30 @('secret', 'ls', '--format', '{{.Name}}')
  Out-Of ($r.Rc -eq 0 -and $ls.Out -match 'sw-sec') "create exit $($r.Rc) $(Brief $r.Out 80); ls: $(Brief $ls.Out 60)"
}
Sweep 'secret-file' {
  $r = P 60 @('run', '--rm', '--secret', 'sw-sec', $img, 'cat', '/run/secrets/sw-sec')
  Out-Of ($r.Rc -eq 0 -and $r.Out -eq 'sweep-s3cret') "exit $($r.Rc), /run/secrets/sw-sec = [$(Brief $r.Out 100)]"
}
Sweep 'secret-env' {
  $r = P 60 @('run', '--rm', '--secret', 'sw-sec,type=env,target=SWENV', $img, 'printenv', 'SWENV')
  Out-Of ($r.Rc -eq 0 -and $r.Out -eq 'sweep-s3cret') "exit $($r.Rc), SWENV = [$(Brief $r.Out 100)]"
}

# ---------------------------------------------------------------- kube play
Sweep 'kube-play' {
  $y = Join-Path $WorkloadDir 'kube.yaml'
  $r = P 120 @('kube', 'play', $y)
  $pod = P 30 @('pod', 'ps', '--format', '{{.Name}}={{.Status}}')
  $c = Wait-Until 30 { (State 'sw-kube-web') -match '^running' }
  $script:kubeLog = (& $podman logs --tail 5 sw-kube-web 2>&1 | Out-String)
  Out-Of ($r.Rc -eq 0 -and $c) "play exit $($r.Rc) $(Brief $r.Out 80); pods: $(Brief $pod.Out 60); container: $(State 'sw-kube-web')"
}
Sweep 'kube-play-hostport' {
  $g = Get-Http 'http://127.0.0.1:18091/' 20 'kube'
  Out-Of $g.Ok "hostPort 18091 -> $($g.Code) [$(Brief $g.Body 60)]; container $(State 'sw-kube-web'), log [$(Brief $kubeLog 60)]"
}
Sweep 'kube-down' {
  $r = P 60 @('kube', 'down', (Join-Path $WorkloadDir 'kube.yaml'))
  $left = P 30 @('pod', 'ps', '--format', '{{.Name}}')
  Out-Of ($r.Rc -eq 0 -and $left.Out -notmatch 'sw-kube') "down exit $($r.Rc) $(Brief $r.Out 80); pods left: [$(Brief $left.Out 60)]"
}

# ---------------------------------------------------------------- private registry: htpasswd, login, push
if ((Pull $regImg) -and (Pull $htpImg)) {
  $af = Join-Path $tmp 'auth.json'
  $h = (& $podman run --rm $htpImg htpasswd -Bbn swuser swpass 2>&1 | Out-String).Trim()
  if ($LASTEXITCODE -ne 0 -or $h -notmatch '^swuser:') { Infra 'htpasswd' (Brief $h) }
  else {
    $r = Start-Sh 'sw-reg' $regImg (Join-Path $WorkloadDir 'reg.sh') @('-p', '127.0.0.1:18500:5000', '-e', 'REGISTRY_AUTH=htpasswd', '-e', 'REGISTRY_AUTH_HTPASSWD_REALM=sweep', '-e', 'REGISTRY_AUTH_HTPASSWD_PATH=/auth/htpasswd', '-e', "HTPASSWD=$h")
    $up = $LASTEXITCODE -eq 0 -and (Answers 'http://127.0.0.1:18500/v2/' 40)
    Sweep 'registry-up' { Out-Of $up "registry:2 with htpasswd answers on 127.0.0.1:18500 (published port): $up; run: $(Brief $r 80)" }
    if ($up) {
      Sweep 'registry-login' {
        $l = P 60 @('login', '--tls-verify=false', '--authfile', $af, '-u', 'swuser', '-p', 'swpass', '127.0.0.1:18500')
        Out-Of ($l.Rc -eq 0) "exit $($l.Rc) $(Brief $l.Out 120)"
      }
      Sweep 'registry-login-bad-password' {
        $l = P 60 @('login', '--tls-verify=false', '--authfile', (Join-Path $tmp 'auth-bad.json'), '-u', 'swuser', '-p', 'wrong', '127.0.0.1:18500')
        Out-Of ($l.Rc -ne 0) "exit $($l.Rc) (nonzero expected) $(Brief $l.Out 120)"
      }
      & $podman tag $img 127.0.0.1:18500/sw/alpine:1 *> $null
      Sweep 'registry-push-with-auth' {
        $p = P 120 @('push', '--tls-verify=false', '--authfile', $af, '127.0.0.1:18500/sw/alpine:1')
        $tags = ''
        try { $tags = (Invoke-WebRequest -UseBasicParsing -TimeoutSec 10 -Headers @{ Authorization = 'Basic ' + [Convert]::ToBase64String([Text.Encoding]::ASCII.GetBytes('swuser:swpass')) } 'http://127.0.0.1:18500/v2/sw/alpine/tags/list').Content } catch { $tags = "$_" }
        Out-Of ($p.Rc -eq 0 -and $tags -match '"1"') "push exit $($p.Rc) $(Brief $p.Out 140); registry tags: $(Brief $tags 60)"
      }
      Sweep 'registry-push-wrong-creds-rejected' {
        $p = P 120 @('push', '--tls-verify=false', '--creds', 'swuser:wrong', '127.0.0.1:18500/sw/alpine:1')
        Out-Of ($p.Rc -ne 0) "exit $($p.Rc) (nonzero expected) $(Brief $p.Out 120)"
      }
      Sweep 'registry-pull-back' {
        & $podman rmi -f 127.0.0.1:18500/sw/alpine:1 *> $null
        $p = P 120 @('pull', '--tls-verify=false', '--authfile', $af, '127.0.0.1:18500/sw/alpine:1')
        Out-Of ($p.Rc -eq 0) "pull exit $($p.Rc) $(Brief $p.Out 140)"
      }
    }
    & $podman rm -f -t 0 sw-reg *> $null
    & $podman rmi -f 127.0.0.1:18500/sw/alpine:1 *> $null
  }
}

# ---------------------------------------------------------------- networking: none, dns, ports
Sweep 'network-none' {
  $r = P 60 @('run', '--rm', '--network', 'none', $img, 'sh', '-c', 'echo ifaces: $(sed -n 3,9p /proc/net/dev | cut -d: -f1); wget -T 3 -qO- http://1.1.1.1/ >/dev/null 2>&1; echo wget=$?')
  $t = $r.Out -replace '\s+', ' '
  Out-Of ($r.Rc -eq 0 -and $t -match 'ifaces: lo wget=[1-9]') "exit $($r.Rc): $(Brief $t 100)"
}
$dns = P 60 @('run', '--rm', '--dns', '192.0.2.53', '--dns-search', 'sweep.test', $img, 'cat', '/etc/resolv.conf')
Sweep 'dns' { Out-Of ($dns.Rc -eq 0 -and $dns.Out -match 'nameserver 192\.0\.2\.53') "exit $($dns.Rc), resolv.conf: $(Brief $dns.Out 120)" }
Sweep 'dns-search' { Out-Of ($dns.Rc -eq 0 -and $dns.Out -match 'search\s+(\S+\s+)*sweep\.test') "exit $($dns.Rc), resolv.conf: $(Brief $dns.Out 120)" }

Sweep 'port-udp' {
  $r = Start-Sh 'sw-udp' $udpImg (Join-Path $WorkloadDir 'udp.sh') @('-p', '18353:5353/udp')
  $rc = $LASTEXITCODE
  if ($rc -ne 0) { return Out-Of $false "run -p 18353:5353/udp exit ${rc}: $(Brief $r 140)" }
  $bytes = [Text.Encoding]::ASCII.GetBytes('sweep-udp')
  $u = [Net.Sockets.UdpClient]::new()
  $box = @{ log = '' }
  $got = Wait-Until 20 { [void]$u.Send($bytes, $bytes.Length, '127.0.0.1', 18353); Start-Sleep 1; $box.log = (& $podman logs sw-udp 2>&1 | Out-String); $box.log -match 'sweep-udp' }
  $u.Close()
  Out-Of $got "run ok, datagram to 127.0.0.1:18353 reached the container: $got; state $(State 'sw-udp'), log [$(Brief $box.log 60)]"
}
$web = Start-Sh 'sw-web' $webImg (Join-Path $WorkloadDir 'web.sh') @('-p', '127.0.0.2:18080:80')
$webRc = $LASTEXITCODE
Sweep 'port-hostip' {
  $dbg = "state $(State 'sw-web'); ports: $((& $podman port sw-web 2>&1 | Out-String).Trim() -replace '\s+', ' ')"
  if ($webRc -ne 0) { return Out-Of $false "run -p 127.0.0.2:18080:80 exit ${webRc}: $(Brief $web 140)" }
  $g = Get-Http 'http://127.0.0.2:18080/' 20 'sweep'
  Out-Of $g.Ok "127.0.0.2:18080 -> $($g.Code) [$(Brief $g.Body 60)]; $dbg"
}
Sweep 'port-hostip-scope' {
  if ($webRc -ne 0) { return Out-Of $false 'no container' }
  $g = Get-Http 'http://127.0.0.1:18080/' 4 'sweep'
  Out-Of (-not $g.Ok) "127.0.0.1:18080 answers: $($g.Ok) (false expected: the port was bound to 127.0.0.2 only) -> $($g.Code)"
}
& $podman rm -f -t 0 sw-web *> $null
# control: the same server with a plain -p on 127.0.0.1, so a host-IP or pod failure can be told from a server failure
Sweep 'port-plain-control' {
  $r = Start-Sh 'sw-web' $webImg (Join-Path $WorkloadDir 'web.sh') @('-p', '127.0.0.1:18081:80')
  if ($LASTEXITCODE -ne 0) { return Out-Of $false "run exit ${LASTEXITCODE}: $(Brief $r 140)" }
  $g = Get-Http 'http://127.0.0.1:18081/' 20 'sweep'
  Out-Of $g.Ok "127.0.0.1:18081 -> $($g.Code) [$(Brief $g.Body 60)]; state $(State 'sw-web')"
}
& $podman rm -f -t 0 sw-web *> $null

Sweep 'pod-published-port' {
  $p = P 60 @('pod', 'create', '--name', 'sw-pod', '-p', '127.0.0.1:18082:80')
  if ($p.Rc -ne 0) { return Out-Of $false "pod create exit $($p.Rc): $(Brief $p.Out 140)" }
  $r = Start-Sh 'sw-podweb' $webImg (Join-Path $WorkloadDir 'web.sh') @('--pod', 'sw-pod')
  if ($LASTEXITCODE -ne 0) { return Out-Of $false "run --pod exit ${LASTEXITCODE}: $(Brief $r 140)" }
  $g = Get-Http 'http://127.0.0.1:18082/' 20 'sweep'
  $lo = P 30 @('run', '--rm', '--pod', 'sw-pod', $img, 'wget', '-qO-', 'http://127.0.0.1:80/')
  $ps = P 30 @('ps', '-a', '--filter', 'pod=sw-pod', '--format', '{{.Names}}={{.Status}}')
  $wl = (& $podman logs --tail 5 sw-podweb 2>&1 | Out-String)
  Out-Of $g.Ok "host 127.0.0.1:18082 -> $($g.Code) [$(Brief $g.Body 40)]; second container reaches the first on localhost: [$(Brief $lo.Out 40)] rc $($lo.Rc); containers: $(Brief $ps.Out 100); web log: [$(Brief $wl 60)]"
}
& $podman pod rm -f sw-pod *> $null

# ---------------------------------------------------------------- devices
Sweep 'device-null-alias' {
  $r = P 60 @('run', '--rm', '--device', '/dev/null:/dev/sw-null', $img, 'sh', '-c', 'test -c /dev/sw-null && echo x > /dev/sw-null && echo char-device-writable')
  Out-Of ($r.Rc -eq 0 -and $r.Out -match 'char-device-writable') "exit $($r.Rc): $(Brief $r.Out 140)"
}
Sweep 'device-fuse' {
  $r = P 60 @('run', '--rm', '--device', '/dev/fuse', $img, 'ls', '-l', '/dev/fuse')
  Out-Of ($r.Rc -eq 0 -and $r.Out -match '^c') "exit $($r.Rc): $(Brief $r.Out 140)"
}
# The device must work, not only exist: opening /dev/fuse succeeds on Linux without a mount (a read then waits for one).
Sweep 'device-fuse-open' {
  $r = P 60 @('run', '--rm', '--device', '/dev/fuse', $img, 'sh', '-c', 'exec 3<>/dev/fuse && echo fuse-opened')
  Out-Of ($r.Rc -eq 0 -and $r.Out -match 'fuse-opened') "exit $($r.Rc): $(Brief $r.Out 140)"
}
# Diagnosis (info): the engine's own /dev as a privileged container sees it (Podman adds every device of the engine's /dev).
Sweep 'device-engine-dev' {
  $r = P 60 @('run', '--rm', '--privileged', $img, 'sh', '-c', 'ls -l /dev | grep "^c" | awk "{print \$5 \$6 \$NF}" | tr "\n" " "')
  Out-Of ($r.Rc -eq 0 -and $r.Out -match 'fuse') "exit $($r.Rc): $(Brief $r.Out 400)"
}

# ---------------------------------------------------------------- CPU caps by the cgroup's own count (gated on the engines, see
# $Gated): on stock the kernel's exact CPU time of the container under --cpus, 1, 2 and 4 busy processes.
$cpuWinB64 = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes(((Get-Content -Raw (Join-Path $WorkloadDir 'cpuwin.py')) -replace "`r", '')))
foreach ($procs in 1, 2, 4) {
  foreach ($c in 0.5, 1.5) {
    Sweep "cpu-cap-cgroup-$procs-$c" {
      $r = P 120 @('run', '--rm', '--cpus', "$c", $udpImg, 'sh', '-c', "echo $cpuWinB64 | base64 -d >/tmp/w.py && python -u /tmp/w.py $procs")
      $v = if ($r.Out -match 'CPUWIN ([\d.]+)') { [double]$Matches[1] } else { -1 }
      $want = [math]::Min($c, $procs)
      Out-Of ($v -ge 0.9 * $want -and $v -le 1.1 * $want) "--cpus $c, $procs busy: $v cores by cpu.stat usage_usec over 18 s (want $want); exit $($r.Rc) $(Brief $r.Out 200)"
    }
  }
}

# ---------------------------------------------------------------- events: every container start reaches a podman events stream
# Node engine-events-dropped. A stream reader runs from the start; three containers are exec'd in a loop (each exec writes events
# to the same file, as healthcheck probes do) while 20 containers start one by one. Every start must arrive on the stream; the
# events read back from the file afterwards (not streamed) say whether a missing one was written. Stock runs it on the file backend.
Sweep 'events-start-delivered' {
  $g = @(if ($Mode -eq 'stock') { '--events-backend', 'file' })
  $evOut = Join-Path $tmp 'events.txt'; $evErr = Join-Path $tmp 'events.err'
  $since = (Get-Date).ToUniversalTime().AddSeconds(-2).ToString('yyyy-MM-ddTHH:mm:ssZ')
  $evArgs = $g + @('events', '--filter', 'type=container', '--filter', 'event=start', '--format', '{{.ID}}')
  $reader = Start-Process -FilePath $podman -ArgumentList $evArgs -RedirectStandardOutput $evOut -RedirectStandardError $evErr -PassThru -NoNewWindow
  Start-Sleep 3
  # Health-checked every second, as in the app-check run that showed the drops (ADR 0017): the engine's loop probes them.
  foreach ($i in 1..3) { P 60 ($g + @('run', '-d', '--name', "sw-evx$i", '--health-cmd', 'true', '--health-interval', '1s', $img, 'sleep', '600')) | Out-Null }
  $stop = Join-Path $tmp 'ev-stop'
  $load = foreach ($i in 1..3) {
    Start-Job { param($p, $g, $n, $stop) $d = (Get-Date).AddSeconds(150); while ((Get-Date) -lt $d -and -not (Test-Path $stop)) { & $p @g exec $n true *> $null } } -ArgumentList $podman, $g, "sw-evx$i", $stop
  }
  # 20 starts: 10 one by one, then 10 at once.
  $ids = @()
  foreach ($i in 1..10) {
    $o = P 60 ($g + @('run', '-d', '--name', "sw-ev$i", $img, 'true'))
    if ($o.Rc -eq 0) { $ids += ($o.Out -split '\s+' | Where-Object { $_ -match '^[0-9a-f]{64}$' } | Select-Object -Last 1) }
  }
  $par = foreach ($i in 11..20) { Start-Job { param($p, $g, $n, $img) & $p @g run -d --name $n $img true 2>&1 | Out-String } -ArgumentList $podman, $g, "sw-ev$i", $img }
  $par | Wait-Job -Timeout 120 | Out-Null
  foreach ($j in $par) { $ids += ((Receive-Job $j) -split '\s+' | Where-Object { $_ -match '^[0-9a-f]{64}$' } | Select-Object -Last 1) }
  $par | Remove-Job -Force
  $ids = @($ids | Where-Object { $_ })
  Start-Sleep 5
  New-Item -ItemType File -Force $stop | Out-Null
  $load | Wait-Job -Timeout 60 | Out-Null; $load | Remove-Job -Force
  Start-Sleep 5
  try { $reader | Stop-Process -Force -ErrorAction Stop } catch {}
  Copy-Item $evOut, $evErr (Join-Path $Out '.') -ErrorAction SilentlyContinue
  $got = @(if (Test-Path $evOut) { Get-Content $evOut | Where-Object { $_ -match '^[0-9a-f]{64}$' } })
  $other = @(if (Test-Path $evOut) { Get-Content $evOut | Where-Object { $_ -and $_ -notmatch '^[0-9a-f]{64}$' } }) + @(if (Test-Path $evErr) { Get-Content $evErr | Where-Object { $_ } })
  $until = (Get-Date).ToUniversalTime().AddSeconds(1).ToString('yyyy-MM-ddTHH:mm:ssZ')
  Start-Sleep 2
  $inFile = (P 60 ($g + @('events', '--since', $since, '--until', $until, '--filter', 'type=container', '--filter', 'event=start', '--format', '{{.ID}}'))).Out -split '\s+'
  $miss = @($ids | Where-Object { $_ -notin $got })
  $missWritten = @($miss | Where-Object { $_ -in $inFile }).Count
  $execs = (P 60 ($g + @('events', '--since', $since, '--until', $until, '--filter', 'event=exec', '--format', '{{.ID}}'))).Out -split '\s+' | Where-Object { $_ } | Measure-Object | Select-Object -ExpandProperty Count
  $logger = (P 30 @('info', '--format', '{{.Host.EventLogger}}')).Out
  foreach ($i in 1..20) { & $podman @g rm -f "sw-ev$i" *> $null }
  foreach ($i in 1..3) { & $podman @g rm -f -t 0 "sw-evx$i" *> $null }
  Remove-Item $stop -Force -ErrorAction SilentlyContinue
  Out-Of ($ids.Count -eq 20 -and $miss.Count -eq 0) "logger $logger$(if ($g) { ' (file forced)' }); $($ids.Count) of 20 started, $($got.Count) start events streamed ($(@($got | Sort-Object -Unique).Count) containers; a remote stream also replays earlier ones), $($miss.Count) missing ($missWritten of them in the file read back); $execs exec events meanwhile; other stream lines: $(Brief ($other -join ' | ') 300)"
}

# ---------------------------------------------------------------- checkpoint / restore (expected unsupported)
Sweep 'checkpoint-restore' {
  $r = P 60 @('run', '-d', '--name', 'sw-cp', $img, 'sleep', '600')
  if ($r.Rc -ne 0) { return Out-Of $false "run exit $($r.Rc): $(Brief $r.Out)" }
  $c = P 120 @('container', 'checkpoint', 'sw-cp')
  if ($c.Rc -ne 0) { return Out-Of $false "checkpoint exit $($c.Rc): $(Brief $c.Out 200)" }
  $s = P 120 @('container', 'restore', 'sw-cp')
  Out-Of ($s.Rc -eq 0 -and (State 'sw-cp') -match '^running') "checkpoint ok; restore exit $($s.Rc) $(Brief $s.Out 100), state $(State 'sw-cp')"
}

# ---------------------------------------------------------------- stop signal / timeout
Sweep 'stop-signal' {
  $r = Start-Sh 'sw-sig' $img (Join-Path $WorkloadDir 'sig.sh') @('--stop-signal', 'SIGUSR1')
  if ($LASTEXITCODE -ne 0) { return Out-Of $false "run exit ${LASTEXITCODE}: $(Brief $r 140)" }
  Wait-Until 15 { (& $podman logs sw-sig 2>&1 | Out-String) -match 'ready' } | Out-Null
  $s = P 40 @('stop', 'sw-sig')
  $log = (& $podman logs sw-sig 2>&1 | Out-String)
  Out-Of ($log -match 'got-USR1') "stop exit $($s.Rc) in $($s.Secs) s; the process saw USR1: $($log -match 'got-USR1'); state $(State 'sw-sig')"
}
Sweep 'stop-timeout' {
  $r = Start-Sh 'sw-stp' $img (Join-Path $WorkloadDir 'ignore-term.sh') @('--stop-timeout', '3')
  if ($LASTEXITCODE -ne 0) { return Out-Of $false "run exit ${LASTEXITCODE}: $(Brief $r 140)" }
  Wait-Until 15 { (& $podman logs sw-stp 2>&1 | Out-String) -match 'ready' } | Out-Null
  $s = P 40 @('stop', 'sw-stp')
  $st = State 'sw-stp'
  Out-Of ($s.Secs -ge 2.5 -and $s.Secs -lt 8 -and $st -match 'exit=137') "stop took $($s.Secs) s (about 3 expected, default would be 10), state $st"
}

# ---------------------------------------------------------------- health: start period, startup healthcheck
Sweep 'health-start-period' {
  $r = P 60 @('run', '-d', '--name', 'sw-hsp', '--health-cmd', 'test -f /tmp/ok', '--health-interval', '2s', '--health-retries', '1', '--health-start-period', '40s', $img, 'sleep', '600')
  if ($r.Rc -ne 0) { return Out-Of $false "run exit $($r.Rc): $(Brief $r.Out)" }
  Start-Sleep 10
  $early = Health 'sw-hsp'
  P 30 @('exec', 'sw-hsp', 'touch', '/tmp/ok') | Out-Null
  $box = @{ h = '' }
  $ok = Wait-Until 30 { $box.h = Health 'sw-hsp'; $box.h -eq 'healthy' }
  $man = ''
  if (-not $ok) { $m = P 30 @('healthcheck', 'run', 'sw-hsp'); $man = "; no scheduled run: podman healthcheck run exit $($m.Rc), status then $(Health 'sw-hsp')" }
  Out-Of ($early -eq 'starting' -and $ok) "failing check inside the start period: status $early (starting expected); after the check passes: $($box.h)$man"
}
# Startup healthcheck status, by hand (1 h intervals, so no scheduler interferes; stock runs the same): in Podman's healthcheck.go
# (5.7 and 6.2) a failing startup check outside a start period counts toward the regular --health-retries, so the status goes
# starting, starting, unhealthy with --health-retries 3, and healthy once the startup check passes.
Sweep 'health-startup-status' {
  $r = P 60 @('run', '-d', '--name', 'sw-hss', '--health-startup-cmd', 'test -f /tmp/up', '--health-startup-interval', '1h', '--health-startup-retries', '100',
    '--health-cmd', 'true', '--health-interval', '1h', '--health-retries', '3', $img, 'sleep', '600')
  if ($r.Rc -ne 0) { return Out-Of $false "run exit $($r.Rc): $(Brief $r.Out)" }
  $seq = @(Health 'sw-hss')
  foreach ($i in 1..4) { P 30 @('healthcheck', 'run', 'sw-hss') | Out-Null; $seq += Health 'sw-hss' }
  P 30 @('exec', 'sw-hss', 'touch', '/tmp/up') | Out-Null
  foreach ($i in 1..2) { P 30 @('healthcheck', 'run', 'sw-hss') | Out-Null; $seq += Health 'sw-hss' }
  $want = 'starting starting starting unhealthy unhealthy healthy healthy'
  Out-Of (($seq -join ' ') -eq $want) "status at start, after 4 failing and 2 passing startup runs: $($seq -join ' ') (Podman's code: $want)"
}
# Startup healthcheck scheduling (engines; stock schedules with systemd timers, which do not run for this CI user): Podman runs the
# startup check every --health-startup-interval until it passes, then the regular check every --health-interval.
Sweep 'health-startup-interval' {
  if ($Mode -eq 'stock') { return Out-Of $true 'not run: stock schedules healthchecks with systemd timers, which do not run in this CI session' }
  $r = P 60 @('run', '-d', '--name', 'sw-hst', '--health-startup-cmd', 'test -f /tmp/up', '--health-startup-interval', '2s', '--health-startup-retries', '100',
    '--health-cmd', 'true', '--health-interval', '60s', '--health-retries', '100', $img, 'sleep', '600')
  if ($r.Rc -ne 0) { return Out-Of $false "run exit $($r.Rc): $(Brief $r.Out)" }
  Start-Sleep 14
  $streak = (& $podman inspect --format '{{.State.Health.FailingStreak}}' sw-hst 2>&1 | Out-String).Trim()
  P 30 @('exec', 'sw-hst', 'touch', '/tmp/up') | Out-Null
  $sw = [Diagnostics.Stopwatch]::StartNew()
  $box = @{ h = '' }
  $ok = Wait-Until 40 { $box.h = Health 'sw-hst'; $box.h -eq 'healthy' }
  $up = [math]::Round($sw.Elapsed.TotalSeconds, 1)
  # Log entries (Podman keeps the last 5): the newest Start must not change within 12 s once the 60 s regular check took over.
  $lastStart = { (& $podman inspect --format '{{range .State.Health.Log}}{{.Start}}|{{end}}' sw-hst 2>&1 | Out-String).Trim().TrimEnd('|').Split('|')[-1] }
  $a = & $lastStart; Start-Sleep 12; $b = & $lastStart
  $n = if ($streak -match '^\d+$') { [int]$streak } else { -1 }
  Out-Of ($n -ge 2 -and $ok -and $up -le 10 -and $a -eq $b) "14 s of a failing startup check every 2 s: failing streak $streak (2 or more expected: the interval counts from the end of a probe, as Podman's timer, and a probe takes up to 5 s in the rewrite modes; the regular 60 s interval gives 0); healthy $up s after it passes (status $($box.h), 10 s at most); newest check $a, 12 s later $b (unchanged expected, regular interval 60 s)"
}

# ---------------------------------------------------------------- one running container for cp, exec, stats
$x = P 60 @('run', '-d', '--name', 'sw-x', $img, 'sleep', '600')
Sweep 'cp-file' {
  if ($x.Rc -ne 0) { return Out-Of $false "no container: $(Brief $x.Out)" }
  $in = Join-Path $tmp 'cp-in.txt'; $back = Join-Path $tmp 'cp-back.txt'
  [IO.File]::WriteAllText($in, 'sweep-cp')
  $a = P 60 @('cp', $in, 'sw-x:/tmp/in.txt')
  $cat = P 30 @('exec', 'sw-x', 'cat', '/tmp/in.txt')
  $b = P 60 @('cp', 'sw-x:/tmp/in.txt', $back)
  $got = if (Test-Path $back) { (Get-Content -Raw $back).Trim() } else { '<missing>' }
  Out-Of ($a.Rc -eq 0 -and $cat.Out -eq 'sweep-cp' -and $b.Rc -eq 0 -and $got -eq 'sweep-cp') "to container exit $($a.Rc) $(Brief $a.Out 60) content [$(Brief $cat.Out 30)]; back exit $($b.Rc) $(Brief $b.Out 60) content [$got]"
}
Sweep 'cp-dir' {
  if ($x.Rc -ne 0) { return Out-Of $false 'no container' }
  $d = Join-Path $tmp 'cpdir'; $d2 = Join-Path $tmp 'cpdir-back'
  New-Item -ItemType Directory -Force (Join-Path $d 'sub') | Out-Null
  [IO.File]::WriteAllText((Join-Path $d 'a.txt'), 'a'); [IO.File]::WriteAllText((Join-Path $d 'sub' | Join-Path -ChildPath 'b.txt'), 'b')
  New-Item -ItemType Directory -Force $d2 | Out-Null
  $a = P 60 @('cp', $d, 'sw-x:/tmp/')
  $ls = P 30 @('exec', 'sw-x', 'sh', '-c', 'find /tmp/cpdir -type f | sort')
  $b = P 60 @('cp', 'sw-x:/tmp/cpdir', $d2)
  $n = @(Get-ChildItem $d2 -Recurse -File -ErrorAction SilentlyContinue).Count
  Out-Of ($a.Rc -eq 0 -and $b.Rc -eq 0 -and $n -eq 2) "to container exit $($a.Rc) files [$(Brief $ls.Out 80)]; back exit $($b.Rc), $n files (2 expected) $(Brief $b.Out 60)"
}
Sweep 'exec-t-no-stdin-tty' {
  if ($x.Rc -ne 0) { return Out-Of $false 'no container' }
  $r = P 30 @('exec', '-t', 'sw-x', 'tty')
  Out-Of ($r.Rc -eq 0 -and $r.Out -match '/dev/pts/') "exec -t (client stdin is not a terminal): exit $($r.Rc) [$(Brief $r.Out 100)]"
}
Sweep 'exec-it-pty' {
  if ($x.Rc -ne 0) { return Out-Of $false 'no container' }
  if (-not $IsLinux) { return Out-Of $true 'not run: the Windows runner has no pty for the client (exec -t above covers the engine side)' }
  $r = Invoke-Timed 40 @('-qec', "$podman exec -it sw-x sh -c 'tty; stty size'", '/dev/null') 'script'
  Out-Of ($r.Rc -eq 0 -and $r.Out -match '/dev/pts/') "podman exec -it under script(1): exit $($r.Rc) [$(Brief $r.Out 100)]"
}
Sweep 'stats-no-stream' {
  if ($x.Rc -ne 0) { return Out-Of $false 'no container' }
  $r = P 60 @('stats', '--no-stream', '--format', '{{.Name}} cpu={{.CPUPerc}} mem={{.MemUsage}} pids={{.PIDs}}', 'sw-x')
  Out-Of ($r.Rc -eq 0 -and $r.Out -match 'sw-x' -and $r.Out -notmatch 'mem=0B') "exit $($r.Rc): $(Brief $r.Out 120)"
}

# ---------------------------------------------------------------- logs --since / --tail
$lg = Start-Sh 'sw-log' $img (Join-Path $WorkloadDir 'logs.sh')
$lgRc = $LASTEXITCODE
Wait-Until 30 { (& $podman logs sw-log 2>&1 | Out-String) -match 'L8' } | Out-Null
Sweep 'logs-tail' {
  if ($lgRc -ne 0) { return Out-Of $false "run exit ${lgRc}: $(Brief $lg)" }
  $r = P 30 @('logs', '--tail', '2', 'sw-log')
  $t = $r.Out -replace '\s+', ' '
  Out-Of ($r.Rc -eq 0 -and $t -eq 'L7 L8') "exit $($r.Rc): [$(Brief $t 60)] (L7 L8 expected)"
}
Sweep 'logs-since' {
  if ($lgRc -ne 0) { return Out-Of $false 'no container' }
  Start-Sleep 1
  $r = P 30 @('logs', '--since', '3s', 'sw-log')
  $t = $r.Out -replace '\s+', ' '
  Out-Of ($r.Rc -eq 0 -and $t -eq 'L6 L7 L8') "exit $($r.Rc): [$(Brief $t 60)] (L6 L7 L8 expected, L1-L5 are older than 3 s)"
}

# ---------------------------------------------------------------- system df, image prune, volume export/import
Sweep 'system-df' {
  $r = P 60 @('system', 'df')
  $f = P 60 @('system', 'df', '--format', '{{.Type}}={{.Total}}/{{.Size}}')
  Out-Of ($r.Rc -eq 0 -and $r.Out -match 'Images' -and $r.Out -match 'Containers' -and $f.Rc -eq 0) "exit $($r.Rc), formatted exit $($f.Rc): $(Brief $f.Out 120)"
}
Sweep 'image-prune' {
  $c = P 60 @('run', '-d', '--name', 'sw-c1', $img, 'sleep', '600')
  if ($c.Rc -ne 0) { return Out-Of $false "run exit $($c.Rc)" }
  $a = P 60 @('commit', 'sw-c1', 'sw-dangle:v')
  P 30 @('exec', 'sw-c1', 'touch', '/tmp/changed') | Out-Null
  $b = P 60 @('commit', 'sw-c1', 'sw-dangle:v')
  if ($a.Rc -ne 0 -or $b.Rc -ne 0) { return Out-Of $false "commit exits $($a.Rc)/$($b.Rc): $(Brief $a.Out 60) $(Brief $b.Out 60)" }
  $idA = ($a.Out -split '\s+' | Select-Object -Last 1).Replace('sha256:', '')
  $before = (& $podman images --filter dangling=true --format '{{.ID}}' 2>&1 | Out-String) -replace '\s+', ' '
  $pr = P 120 @('image', 'prune', '-f')
  $after = (& $podman images --filter dangling=true --format '{{.ID}}' 2>&1 | Out-String) -replace '\s+', ' '
  $short = $idA.Substring(0, [math]::Min(12, $idA.Length))
  & $podman rmi -f sw-dangle:v *> $null
  Out-Of ($pr.Rc -eq 0 -and $before -match $short -and $after -notmatch $short) "dangling before: [$(Brief $before 60)], prune exit $($pr.Rc) $(Brief $pr.Out 60), dangling after: [$(Brief $after 60)]"
}
Sweep 'volume-export-import' {
  $tar = Join-Path $tmp 'vol.tar'
  $c = P 60 @('volume', 'create', 'sw-v')
  $w = P 60 @('run', '--rm', '-v', 'sw-v:/d', $img, 'sh', '-c', 'echo sweep-vol > /d/f')
  $e = P 60 @('volume', 'export', 'sw-v', '-o', $tar)
  $size = if (Test-Path $tar) { (Get-Item $tar).Length } else { -1 }
  $c2 = P 60 @('volume', 'create', 'sw-v2')
  $i = P 60 @('volume', 'import', 'sw-v2', $tar)
  $r = P 60 @('run', '--rm', '-v', 'sw-v2:/d', $img, 'cat', '/d/f')
  Out-Of ($e.Rc -eq 0 -and $i.Rc -eq 0 -and $r.Out -eq 'sweep-vol') "export exit $($e.Rc) ($size bytes) $(Brief $e.Out 60); import exit $($i.Rc) $(Brief $i.Out 60); content [$(Brief $r.Out 40)]"
}

# ---------------------------------------------------------------- restart policies across an engine restart (last: it restarts the engine)
if ($Mode -eq 'stock') {
  Skip 'restart-always-after-engine-restart' 'stock Podman has no engine process to restart; on Linux the equivalent is a reboot with podman-restart.service enabled'
  Skip 'restart-unless-stopped-after-engine-restart' 'as above'
} else {
  foreach ($p in @(@('sw-rb', 'always'), @('sw-ru', 'unless-stopped'), @('sw-rn', 'no'), @('sw-rs', 'unless-stopped'))) {
    P 60 @('run', '-d', '--name', $p[0], '--restart', $p[1], $img, 'sleep', '600') | Out-Null
  }
  P 60 @('stop', '-t', '0', 'sw-rs') | Out-Null   # stopped by the user: unless-stopped must keep it down
  $up = Restart-Engine
  Log "engine restarted: $up"
  Start-Sleep 20
  $st = @{}
  # The engine starts the policy containers in the background once the service answers: poll for the always one, then read all.
  if ($up) { Wait-Until 60 { (State 'sw-rb') -match '^running' } | Out-Null }
  foreach ($n in 'sw-rb', 'sw-ru', 'sw-rn', 'sw-rs') { $st[$n] = if ($up) { State $n } else { 'engine did not answer' } }
  Sweep 'restart-always-after-engine-restart' { Out-Of ($st['sw-rb'] -match '^running') "--restart always, after the engine came back: $($st['sw-rb'])" }
  Sweep 'restart-unless-stopped-after-engine-restart' { Out-Of ($st['sw-ru'] -match '^running') "--restart unless-stopped: $($st['sw-ru'])" }
  Sweep 'restart-no-policy-stays-stopped' { Out-Of ($st['sw-rn'] -match '^(exited|stopped|created)') "no --restart policy: $($st['sw-rn']) (exited expected)" }
  Sweep 'restart-unless-stopped-user-stopped-stays-stopped' { Out-Of ($st['sw-rs'] -match '^(exited|stopped|created)') "--restart unless-stopped, stopped by the user before the restart: $($st['sw-rs']) (exited expected)" }
}

Clean
Remove-Item $tmp -Recurse -Force -ErrorAction SilentlyContinue   # auth.json is 0600 and owned by the CI user
Remove-Images $img, $webImg, $udpImg, $regImg, $htpImg
