# lhns/agent-workspace on podman-portable's docker, as the standard CI user (workflow workloads-agent-workspace.yml).
# The share is $Root: the agent-workspace checkout ($Root\agent-workspace) is under it, so compose's ./agents and ./shared
# binds and the workspace (the checkout itself, as in agent-workspace's own Windows CI) are visible to the engine.
# Every result is one line in $Root\results\aw.txt: "AW PASS|FAIL <name> <detail>" (a FAIL fails the job) or
# "AW INFO <name> <detail>" (a measurement or an expected failure). No API keys are used.
#   -Part probe    docker info, bind variants (compose and docker run, under and outside the share), engine auto-start with
#                  the share, replace-by-rename while a container reads the file (gvisor-windows ADR 0032)
#   -Part harness  one harness image: smoke test, git status, files both ways, uid; claude: start/launch tests, AGENTS_DOCKER;
#                  hermes: state tests
#   -Part time     run-agent --exec true: first (with pulls), warm, after an engine stop (auto-start)
param([Parameter(Mandatory)][string]$Root, [Parameter(Mandatory)][string]$Exe, [Parameter(Mandatory)][string]$Part,
  [string]$Harness = 'claude', [string]$Mode = 'native', [string]$AwRef = 'main', [string]$ShareHandles = '')
$ErrorActionPreference = 'Continue'
$results = "$Root\results"; New-Item -ItemType Directory -Force $results | Out-Null
$out = "$results\aw.txt"
function Rec([string]$kind, [string]$name, [string]$detail) {
  $d = ($detail -replace '\s+', ' ').Trim(); if ($d.Length -gt 400) { $d = $d.Substring(0, 400) + '...' }
  "AW $kind $name $d" | Tee-Object -FilePath $out -Append | Write-Host
}
function Check([string]$name, [bool]$ok, [string]$detail) { Rec $(if ($ok) { 'PASS' } else { 'FAIL' }) $name $detail }
function Tail([string]$s, [int]$n = 6) { (($s -split "`r?`n" | Where-Object { $_.Trim() }) | Select-Object -Last $n) -join ' | ' }

switch ($Mode) {
  'native' { $env:WINSTUB_FSMODE = 'native' }
  'rewrite' { $env:WINSTUB_FSMODE = 'rewrite'; $env:WINSTUB_KEEP_AVX512 = '1' }
  'rewrite-fxsave' { $env:WINSTUB_FSMODE = 'rewrite'; $env:WINSTUB_FPMODE = 'fxsave' }
  default { throw "unknown mode $Mode" }
}
Rec INFO mode "$Mode part=$Part harness=$Harness share-handles=$(if ($ShareHandles) { $ShareHandles } else { 'default' }) user=$env:USERNAME"
& $Exe install | Out-Null
$bin = "$env:LOCALAPPDATA\podman-portable\bin"
$env:PATH = "$bin;$env:PATH"  # what a new terminal gets after `install` (it edits the user PATH in the registry)
$docker = "$bin\docker.exe"
$alpine = 'mirror.gcr.io/library/alpine:3.20'
$sw = [Diagnostics.Stopwatch]::StartNew()
# ShareHandles: --share-handles of the start (gvisor-windows ADR 0036); auto-starts keep it.
& $Exe start --share $Root @(if ($ShareHandles) { '--share-handles', $ShareHandles })
Check engine-start ($LASTEXITCODE -eq 0) "start --share $Root took $([int]$sw.Elapsed.TotalSeconds) s"

# Runs a command line through cmd.exe (as a user's terminal would), stdin closed (the launchers then pass -T), output and
# exit code captured; killed after $timeout s.
function Cmd([string]$line, [int]$timeout = 2400, [string]$cwd = $Root) {
  $psi = [Diagnostics.ProcessStartInfo]::new('cmd.exe')
  $psi.Arguments = '/d /s /c "' + $line + ' 2>&1"'
  $psi.UseShellExecute = $false; $psi.RedirectStandardOutput = $true; $psi.RedirectStandardInput = $true; $psi.WorkingDirectory = $cwd
  $t = [Diagnostics.Stopwatch]::StartNew()
  $p = [Diagnostics.Process]::Start($psi); $p.StandardInput.Close()
  $read = $p.StandardOutput.ReadToEndAsync()
  if (-not $p.WaitForExit($timeout * 1000)) { $p.Kill($true); $p.WaitForExit() ; $rc = 124 } else { $rc = $p.ExitCode }
  $o = $read.GetAwaiter().GetResult()
  Write-Host "> $line  (exit $rc, $([math]::Round($t.Elapsed.TotalSeconds, 1)) s)"; Write-Host $o.TrimEnd()
  [pscustomobject]@{ rc = $rc; out = $o; secs = [math]::Round($t.Elapsed.TotalSeconds, 1) }
}

$aw = "$Root\agent-workspace"
function Setup-Aw {
  if (-not (Test-Path $aw)) {
    git clone -q https://github.com/lhns/agent-workspace $aw
    git -C $aw checkout -q $AwRef
  }
  Rec INFO agent-workspace "$(git -C $aw rev-parse HEAD)"
  # The launcher refuses an unedited .env (and would pause).
  if (-not (Test-Path "$aw\.env")) { (Get-Content -Raw "$aw\.env.example") + "`n# ci`n" | Set-Content -NoNewline "$aw\.env" }
}
# run-agent.bat with the checkout as the workspace (in the container at /c/aw/agent-workspace).
function Agent([string]$argline, [int]$timeout = 2400) { Cmd "`"$aw\run-agent.bat`" --workdir `"$aw`" $argline" $timeout $aw }
$wsTarget = '/' + $aw.Substring(0, 1).ToLower() + $aw.Substring(2).Replace('\', '/')
# What run.bat leaves after its runs: it moves shared\.launch\<id>\last-harness onto shared\.last-harness (a replace by
# rename of a file the launcher core just read) and removes shared\.launch\<id>; "Access is denied." is one of the two.
function Leftovers([string]$label) {
  $dirs = @(Get-ChildItem -Directory "$aw\shared\.launch" -ErrorAction SilentlyContinue)
  $lh = Get-Item "$aw\shared\.last-harness" -ErrorAction SilentlyContinue
  $lhs = if ($lh) { "'$((Get-Content -Raw $lh.FullName).Trim())' written $([int]((Get-Date) - $lh.LastWriteTime).TotalSeconds) s ago" } else { 'missing' }
  $left = @($dirs | ForEach-Object { "$($_.Name)[$(@(Get-ChildItem -Name $_.FullName) -join ',')]" }) -join ' '
  Rec INFO "leftovers-$label" "shared\.launch holds $($dirs.Count) run folders $left; shared\.last-harness $lhs"
}

if ($Part -eq 'probe') {
  # 1. What the launcher reads to pick Linux or Windows images.
  $r = Cmd 'docker info -f "{{.OSType}}"'
  $platform = if ("$($r.out)".Trim() -ieq 'windows') { 'windows' } else { 'linux' }
  Rec INFO docker-info-ostype "exit $($r.rc): $(Tail $r.out 3)"
  $r2 = Cmd 'docker info -f "{{.Host.OS}}"'
  Rec INFO docker-info-host-os "exit $($r2.rc): $(Tail $r2.out 2)"
  $r3 = Cmd 'docker info -f "{{json .SecurityOptions}}"'
  Rec INFO docker-info-securityoptions "exit $($r3.rc): $(Tail $r3.out 2)"
  # run.bat keeps stdout only (2^>nul); anything but "windows" is Linux.
  $o = & $docker info -f '{{.OSType}}' 2>$null | Out-String
  Check platform-linux ("$o".Trim() -ine 'windows') "stdout '$("$o".Trim())' -> $platform"

  # 2. Bind mounts: a folder under the share and one outside it, every spelling compose and docker run take.
  $cb = "$Root\cb"; New-Item -ItemType Directory -Force "$cb\d" | Out-Null
  [IO.File]::WriteAllText("$cb\d\x.txt", "bind-ok`n")
  $outsideDir = "$env:TEMP\aw-outside"  # in the user's profile, outside the share
  New-Item -ItemType Directory -Force $outsideDir | Out-Null
  [IO.File]::WriteAllText("$outsideDir\x.txt", "bind-ok`n")
  $unix = '/' + $cb.Substring(0, 1).ToLower() + $cb.Substring(2).Replace('\', '/') + '/d'
  $svc = {
    param($name, $vol)
    "  ${name}:`n    image: $alpine`n    command: [cat, /m/x.txt]`n    volumes:`n$vol"
  }
  $long = { param($src, $extra = '') "      - type: bind`n        source: '$src'`n        target: /m`n$extra" }
  $yaml = "services:`n" + ((
      (& $svc 'long-abs' (& $long "$cb\d")),
      (& $svc 'long-rel' (& $long './d')),
      (& $svc 'long-nocreate' (& $long './d' "        bind:`n          create_host_path: false`n")),
      (& $svc 'short-rel' "      - ./d:/m`n"),
      (& $svc 'short-abs' "      - '$cb\d:/m'`n"),
      (& $svc 'long-unixpath' (& $long $unix)),
      (& $svc 'long-outside' (& $long $outsideDir))
    ) -join "`n")
  Set-Content "$cb\compose.yaml" $yaml -Encoding ascii
  Write-Host $yaml
  Cmd "docker pull $alpine" | Out-Null
  foreach ($s in 'long-abs', 'long-rel', 'long-nocreate', 'short-rel', 'short-abs') {
    $r = Cmd "docker compose -f `"$cb\compose.yaml`" run --rm -T $s" 600 $cb
    Check "compose-bind-$s" ($r.rc -eq 0 -and $r.out -match 'bind-ok') "exit $($r.rc): $(Tail $r.out 3)"
  }
  # A Git Bash style path (/c/...) in a compose file: recorded, not required.
  $r = Cmd "docker compose -f `"$cb\compose.yaml`" run --rm -T long-unixpath" 600 $cb
  Rec INFO compose-bind-long-unixpath "exit $($r.rc): $(Tail $r.out 3)"
  $r = Cmd "docker compose -f `"$cb\compose.yaml`" run --rm -T long-outside" 600 $cb
  Rec INFO compose-bind-outside-share "$outsideDir exit $($r.rc): $(Tail $r.out 3)"
  $r = Cmd "docker run --rm -v `"$cb\d:/m`" $alpine cat /m/x.txt" 600
  Check docker-run-bind ($r.rc -eq 0 -and $r.out -match 'bind-ok') "exit $($r.rc): $(Tail $r.out 3)"
  $r = Cmd "docker run --rm -v `"${outsideDir}:/m`" $alpine cat /m/x.txt" 600
  Rec INFO docker-run-bind-outside-share "exit $($r.rc): $(Tail $r.out 3)"
  # uid 1000 (agent-workspace's agent user) writes into a folder Windows made and runs a script Windows wrote.
  [IO.File]::WriteAllText("$cb\d\run.sh", "#!/bin/sh`necho script-ok`n")
  $o = & $docker run --rm --user 1000:1000 -v "$cb\d:/m" $alpine sh -c 'id; ls -ln /m; echo u > /m/u.txt && /m/run.sh && umask 077 && rm -f /m/p && touch /m/p && stat -c %a /m/p' 2>&1 | Out-String
  Write-Host $o
  Check share-non-root ($LASTEXITCODE -eq 0 -and $o -match 'script-ok' -and $o -match '(?m)^600\s*$' -and (Test-Path "$cb\d\u.txt")) (Tail $o 6)

  # Piped stdin must end the container at EOF: through the podman client (unix socket) and through docker compose (named pipe).
  $r = Cmd "echo hello | docker run -i --rm $alpine cat" 90
  Rec INFO stdin-eof-docker-run "exit $($r.rc) (124 = still running after 90 s): $(Tail $r.out 2)"
  "services:`n  cat:`n    image: $alpine`n    command: [cat]`n    stdin_open: true`n" | Set-Content "$cb\stdin.yaml" -Encoding ascii
  $r = Cmd "echo hello | docker compose -f `"$cb\stdin.yaml`" run --rm -T cat" 90 $cb
  Rec INFO stdin-eof-compose-run "exit $($r.rc) (124 = still running after 90 s): $(Tail $r.out 2)"

  # lchown of a dangling symlink, as an image unpack does (the opencode image: lchown .../bin/opencode: no such file or directory).
  foreach ($v in @(@('volume', 'awvol:/v'), @('share', "${cb}:/v"))) {
    $o = & $docker run --rm -v $v[1] $alpine sh -c 'rm -rf /v/ln; mkdir -p /v/ln && cd /v/ln && ln -s missing dangling && ln -s /etc/hostname good && chown -h 1000:1000 good; echo good=$?; chown -h 1000:1000 dangling; echo dangling=$?; ls -ln' 2>&1 | Out-String
    Write-Host $o
    Rec INFO "lchown-symlink-$($v[0])" (Tail $o 6)
  }
  & $docker volume rm -f awvol | Out-Null

  # 3. Replace by rename (an editor's safe save: write a temp file, MoveFileEx onto the original) while a container reads the
  # file. gvisor-windows ADR 0032: a parked host handle (held while the guest uses the file at least once a second) makes it fail.
  Add-Type -Namespace AwW -Name K -MemberDefinition '[DllImport("kernel32.dll", SetLastError = true, CharSet = CharSet.Unicode)] public static extern bool MoveFileExW(string a, string b, int f);'
  $rn = "$Root\rn"; New-Item -ItemType Directory -Force $rn | Out-Null
  [IO.File]::WriteAllText("$rn\f.txt", "v0`n")
  # One safe save; on failure retry every 50 ms for up to 5 s. Returns the first try's error (0 = ok) and the ms until it worked.
  $script:gen = 0
  function SafeSave {
    $script:gen++
    $tmp = "$rn\f.txt.tmp$($script:gen)"
    [IO.File]::WriteAllText($tmp, "v$($script:gen)`n")
    $t = [Diagnostics.Stopwatch]::StartNew(); $first = -1; $err = 0
    while ($true) {
      if ([AwW.K]::MoveFileExW($tmp, "$rn\f.txt", 1)) { break }
      $err = [Runtime.InteropServices.Marshal]::GetLastWin32Error()
      if ($first -lt 0) { $first = $err }
      if ($t.ElapsedMilliseconds -gt 5000) { Remove-Item -Force $tmp -ErrorAction SilentlyContinue; return [pscustomobject]@{ first = $first; ms = -1; err = $err } }
      Start-Sleep -Milliseconds 50
    }
    [pscustomobject]@{ first = [math]::Max($first, 0); ms = $t.ElapsedMilliseconds; err = 0 }
  }
  function SaveSeries([string]$label, [int]$n = 20) {
    $rs = 1..$n | ForEach-Object { SafeSave; Start-Sleep -Milliseconds 250 }
    $failedFirst = @($rs | Where-Object { $_.first -ne 0 })
    $never = @($rs | Where-Object { $_.ms -lt 0 })
    $waits = @($failedFirst | Where-Object { $_.ms -ge 0 } | ForEach-Object { $_.ms })
    $codes = (@($failedFirst | ForEach-Object { $_.first }) | Sort-Object -Unique) -join ','
    $mx = if ($waits) { ($waits | Measure-Object -Maximum).Maximum } else { 0 }
    $avg = if ($waits) { [int]($waits | Measure-Object -Average).Average } else { 0 }
    Rec INFO "rename-$label" "saves=$n failed-first-try=$($failedFirst.Count) never-within-5s=$($never.Count) win32-errors=[$codes] retry-until-ok-ms: avg=$avg max=$mx"
    $rs
  }
  SaveSeries 'no-reader' | Out-Null
  foreach ($iv in '0.5', '2') {
    $c = & $docker run -d -v "${rn}:/w" $alpine sh -c "while :; do cat /w/f.txt > /dev/null; sleep $iv; done"
    $c = "$c".Trim()
    Start-Sleep 3
    SaveSeries "reader-every-${iv}s" | Out-Null
    # The container must see the content of the last successful save.
    $want = (Get-Content -Raw "$rn\f.txt").Trim()
    $seen = "$(& $docker exec $c cat /w/f.txt)".Trim()
    Check "rename-visible-reader-${iv}s" ($seen -eq $want) "host '$want', container '$seen'"
    # How long after the reader stops a save still fails.
    & $docker rm -f -t 0 $c | Out-Null
    $r = SafeSave
    Rec INFO "rename-after-reader-${iv}s-stopped" "first-try win32 error $($r.first), ok after $($r.ms) ms (-1 = not within 5 s)"
  }

  # 4. A client call auto-starts a stopped engine: it must keep the share of the last start.
  & $Exe stop
  $r = Cmd "docker run --rm -v `"$cb\d:/m`" $alpine cat /m/x.txt" 900
  Check autostart-keeps-share ($r.rc -eq 0 -and $r.out -match 'bind-ok') "exit $($r.rc): $(Tail $r.out 3)"
}

if ($Part -eq 'harness') {
  Setup-Aw
  $h = $Harness
  # agent-workspace's own smoke test: the working directory is the host path, --version, docker client in the image, state
  # and cache writable, the TUI stays up for 25 s in a pty (no API key: a login screen counts as started).
  $r = Agent "--harness $h --exec bash tests/smoke.sh $h $wsTarget" 3600
  Check "smoke-$h" ($r.rc -eq 0) "exit $($r.rc) in $($r.secs) s: $(Tail $r.out 4)"
  $r = Agent "--harness $h --exec git status"
  Check "git-status-$h" ($r.rc -eq 0 -and $r.out -match 'On branch|HEAD detached') "exit $($r.rc): $(Tail $r.out 3)"
  $r = Agent "--harness $h --exec bash -c `"id; ls -lnd . agents tests; touch .aw-touch && echo touched`""
  Rec INFO "ids-$h" "exit $($r.rc): $(Tail $r.out 4)"
  # A file written in the container, read from Windows; one written on Windows, read in the container.
  Remove-Item -Force "$aw\aw-out-$h.txt" -ErrorAction SilentlyContinue
  $r = Agent "--harness $h --exec bash -c `"echo from-container-$h > aw-out-$h.txt`""
  $got = if (Test-Path "$aw\aw-out-$h.txt") { (Get-Content -Raw "$aw\aw-out-$h.txt").Trim() } else { '<missing>' }
  Check "write-from-container-$h" ($r.rc -eq 0 -and $got -eq "from-container-$h") "exit $($r.rc), Windows reads '$got'"
  [IO.File]::WriteAllText("$aw\aw-in-$h.txt", "from-windows-$h`n")
  $r = Agent "--harness $h --exec cat aw-in-$h.txt"
  Check "read-in-container-$h" ($r.rc -eq 0 -and $r.out -match "from-windows-$h") "exit $($r.rc): $(Tail $r.out 2)"
  Leftovers $h
  if ($h -in 'claude', 'cline', 'opencode') {
    $img = (& $docker images --format '{{.Repository}}:{{.Tag}}' | Where-Object { $_ -match "agent-workspace-${h}:" } | Select-Object -First 1)
    if (-not $img) { $img = 'agent-workspace-base' }
    $o = & $docker run --rm --entrypoint bash $img -c "b=`$(readlink -f `$(command -v $h)); echo bin=`$b; ls -lL `$b; find / -xdev -name '.$h' -o -name '$h' -type f -size +20M 2>/dev/null | head -3 | xargs -r ls -l; od -An -c -N4 `$b; grep -E 'MemTotal|MemAvailable' /proc/meminfo; ulimit -v; $h --version; echo rc=`$?" 2>&1 | Out-String
    Write-Host $o
    Rec INFO "binary-$h" "$img $(Tail $o 10)"
  }
  if ($h -eq 'opencode') {
    # Why the opencode image fails: the published one does not unpack (lchown of a dangling symlink), the local build's
    # postinstall finds no binary package. What the base image says about the CPU, libc and the package.
    $o = & $docker run --rm --entrypoint bash agent-workspace-base -c 'grep -m1 -ow -e avx2 /proc/cpuinfo || echo no-avx2; ldd --version | head -1; npm i -g --prefix /tmp/oc opencode-ai@1.19.6 2>&1 | tail -n 12; ls /tmp/oc/lib/node_modules /tmp/oc/lib/node_modules/opencode-ai/node_modules 2>&1 | head; /tmp/oc/bin/opencode --version; echo rc=$?' 2>&1 | Out-String
    Write-Host $o
    Rec INFO opencode-diag (Tail $o 12)
  }
  if ($h -eq 'claude') {
    $r = Agent "--harness claude --exec claude --version"
    Check claude-version ($r.rc -eq 0 -and $r.out -match '\d+\.\d+') "exit $($r.rc): $(Tail $r.out 2)"
    # agent-workspace's own tests of start.sh and launch.sh, as its Windows CI runs them (the checkout is the workspace).
    $r = Agent "--harness claude --exec bash tests/start.test.sh"
    Check start-test ($r.rc -eq 0) "exit $($r.rc): $(Tail $r.out 4)"
    $r = Agent "--harness claude --exec bash tests/launch.test.sh"
    Check launch-test ($r.rc -eq 0) "exit $($r.rc): $(Tail $r.out 4)"
    # Piped stdin reaches the harness (agent-workspace's Linux CI step).
    $r = Cmd "echo hello | `"$aw\run-agent.bat`" --workdir `"$aw`" --harness claude --exec cat" 120 $aw
    Check stdin-pipe ($r.rc -eq 0 -and $r.out -match '(?m)^hello\s*$') "exit $($r.rc): $(Tail $r.out 2)"
    # Docker for the agents (ADR 24 there): remote-docker against an external account. Without a token it must say so in one
    # line and still run the command; a real session needs an account and a token, which CI does not have.
    $env:AGENTS_DOCKER = 'remote-docker'
    $r = Agent "--harness claude --exec bash -c `"docker --version; echo rc=`$?; echo DOCKER_HOST=`$DOCKER_HOST`""
    Remove-Item Env:AGENTS_DOCKER
    Rec INFO agents-docker "exit $($r.rc): $(Tail $r.out 5)"
    Check agents-docker-falls-back ($r.rc -eq 0 -and $r.out -match 'agent-workspace docker:') "exit $($r.rc)"
  }
  if ($h -eq 'opencode') {
    $r = Agent "--harness opencode --exec opencode --version"
    Check "opencode-version-$Mode" ($r.rc -eq 0 -and $r.out -match '\d+\.\d+') "exit $($r.rc): $(Tail $r.out 2)"
  }
  if ($h -eq 'hermes') {
    # hermes runs on the Python uv downloaded (non-PIE, based at 0x1ff000; gvisor-windows ADR 0035).
    $r = Agent "--harness hermes --exec hermes --version"
    Check "hermes-version-$Mode" ($r.rc -eq 0 -and $r.out -match '\d+\.\d+') "exit $($r.rc): $(Tail $r.out 2)"
    foreach ($a in 'set', 'check', 'gateway') {
      $r = Agent "--harness hermes --exec bash tests/hermes-state.test.sh $a"
      $want = @{ set = 'persisted'; check = 'state found'; gateway = 'gateway started' }[$a]
      if ($r.out -match 'HERMES_HOME: unbound variable') {
        # agent-workspace's script is for its Windows image (ADR 27 there), which sets HERMES_HOME; the Linux image does not, so under set -u it stops (docs/agent-workspace.md).
        Rec INFO "hermes-state-$a" "agent-workspace issue, not counted: $(Tail $r.out 2)"
      } else {
        Check "hermes-state-$a" ($r.rc -eq 0 -and $r.out -match $want) "exit $($r.rc): $(Tail $r.out 3)"
      }
    }
  }
}

if ($Part -eq 'time') {
  Setup-Aw
  $r = Agent "--harness $Harness --exec true" 3600
  Check "launch-first-$Harness" ($r.rc -eq 0) "exit $($r.rc)"
  Rec INFO "TIME first-with-pulls" "$($r.secs) s"
  foreach ($i in 1..3) {
    $r = Agent "--harness $Harness --exec true"
    Check "launch-warm-$i" ($r.rc -eq 0) "exit $($r.rc)"
    Rec INFO "TIME warm-$i" "$($r.secs) s"
  }
  & $Exe stop
  $r = Agent "--harness $Harness --exec true" 900
  Check launch-after-stop ($r.rc -eq 0) "exit $($r.rc): $(Tail $r.out 2)"
  Rec INFO "TIME cold-engine-autostart" "$($r.secs) s"
  $r = Agent "--harness $Harness --exec true"
  Rec INFO "TIME warm-after-autostart" "$($r.secs) s (exit $($r.rc))"
  Leftovers time
  # The native claude binary failed to start in native mode (ENOMEM); the same in this mode?
  $r = Agent "--harness $Harness --exec $Harness --version"
  Rec INFO "harness-version-$Mode" "exit $($r.rc): $(Tail $r.out 2)"
  # The parts of a launch: the launcher core container (base image) and the harness container, each a compose run.
  $sw = [Diagnostics.Stopwatch]::StartNew(); & $docker run --rm $alpine true; $t1 = $sw.Elapsed.TotalSeconds
  Rec INFO "TIME docker-run-alpine-true" "$([math]::Round($t1, 1)) s"
  $r = Cmd "docker compose run --rm -T --entrypoint true base" 600 $aw
  Rec INFO "TIME compose-run-base-true" "$($r.secs) s (exit $($r.rc))"
}

& $Exe stop
