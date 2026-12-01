# Node dev loop on the shared folder: npm ci (share vs container-local), .bin symlinks and exec bits, jest, and three file
# watchers (node --watch, chokidar native events, chokidar polling) reacting to edits made from Windows and from a container.
$img = 'docker.io/library/node:22'
$inv = [Globalization.CultureInfo]::InvariantCulture
function Num([string]$s) { [double]::Parse($s, $inv) }
if (Pull $img) {
  $app = "$Share\node-app"
  Remove-Item $app -Recurse -Force -ErrorAction SilentlyContinue
  Copy-Item "$WorkloadDir\app" $app -Recurse
  $mount = @('-v', "$ShareGuest/node-app:/app", '-e', 'APP=/app')

  # --- npm install (lockfile), then the timed npm ci on the share
  $t = Get-Date
  $o = Run-Sh $img "$WorkloadDir\install.sh" ($mount + @('-e', 'MODE=share'))
  $o | Set-Content "$Out\node-npm-share.log"; ($o -split "`n" | Select-Object -Last 12) -join "`n"
  Log "share npm install + ci took $([int]((Get-Date) - $t).TotalSeconds) s"
  $ci = if ($o -match 'NPM ci exit (\d+) secs (\S+) files (\d+) bins (\d+)') { $Matches } else { $null }
  if ($ci) { Check 'npm-ci-on-share' ($ci[1] -eq '0') "exit $($ci[1]) in $($ci[2]) s, $($ci[3]) files, $($ci[4]) bins; install: $(if ($o -match 'NPM install (exit \d+ secs \S+ lock \w+)') { $Matches[1] })" }
  else { Check 'npm-ci-on-share' $false "no result line: $(($o -split "`n" | Select-Object -Last 4) -join ' / ')" }

  # --- control: the same npm ci in a container-local dir
  $c = Run-Sh $img "$WorkloadDir\install.sh" ($mount + @('-e', 'MODE=control'))
  $c | Set-Content "$Out\node-npm-control.log"
  if ($c -match 'NPM ci exit (\d+) secs (\S+) files (\d+) bins (\d+)') {
    $ratio = if ($ci) { ' (share/control {0:N1}x)' -f ((Num $ci[2]) / [math]::Max(0.1, (Num $Matches[2]))) } else { '' }
    Check 'npm-ci-control' ($Matches[1] -eq '0') "exit $($Matches[1]) in $($Matches[2]) s$ratio"
  } else { Check 'npm-ci-control' $false "no result line: $(($c -split "`n" | Select-Object -Last 4) -join ' / ')" }

  # --- symlinks, exec bits, jest on the share copy
  $v = Run-Sh $img "$WorkloadDir\verify.sh" $mount
  $v | Set-Content "$Out\node-verify.log"
  Check 'bin-symlink' (($v -match 'BIN symlink yes') -and ($v -match 'BIN tsc exit 0 \[Version')) (($v -split "`n" | Where-Object { $_ -match '^BIN ' }) -join ' / ')
  Check 'jest-runs' ($v -match 'JEST exit 0') ((($v -split "`n" | Where-Object { $_ -match 'Tests:|JEST exit|Cannot|Error' }) | Select-Object -First 4) -join ' / ')
  # What Windows sees of the same link (informative).
  try {
    $i = Get-Item "$app\node_modules\.bin\tsc" -Force -ErrorAction Stop
    Skip 'windows-view-of-bin-tsc' "LinkType=[$($i.LinkType)] Target=[$($i.Target)] Length=$($i.Length) Attributes=$($i.Attributes)"
  } catch { Skip 'windows-view-of-bin-tsc' "Get-Item failed: $_" }

  # --- do the logs of a detached container work? (podman logs reads the log file of the container's driver)
  function Test-Logs([string]$driver) {
    $c = 'wl-logprobe'
    try {
      & $podman rm -f $c *> $null
      $da = if ($driver) { @('--log-driver', $driver) } else { @() }
      & $podman run -d --name $c @da $img sh -c 'echo hello-from-detached; sleep 4' *> $null
      $box = @{ l = '' }
      $live = Wait-Until 10 { $box.l = (& $podman logs $c 2>&1 | Out-String).Trim(); $box.l -match 'hello-from-detached' }
      $cfg = (& $podman inspect --format '{{.HostConfig.LogConfig.Type}} {{.LogPath}}' $c 2>&1 | Out-String).Trim()
      & $podman wait $c *> $null
      $after = (& $podman logs $c 2>&1 | Out-String).Trim()
      "$(if ($driver) { $driver } else { 'default' }): running=$(if ($live) { 'line seen' } else { "empty [$($box.l)]" }), after exit=[$after], config [$cfg]"
    } finally { & $podman rm -f $c *> $null }
  }
  $r = @(); foreach ($d in '', 'json-file', 'k8s-file', 'json-file', '') { $r += Test-Logs $d }
  $drv = (& $podman info --format '{{.Host.LogDriver}}' 2>&1 | Out-String).Trim()
  Log "logs probe: $($r -join ' | ')"
  Check 'detached-container-logs' (-not ($r | Where-Object { $_ -notmatch 'running=line seen' })) "host log driver [$drv]; $($r -join ' | ')"

  # --- watchers
  $w = 'wl-watch'
  $wj = $null
  try {
    & $podman rm -f $w *> $null
    # Foreground in a job: the client's attach delivers the output (see the logs probe above).
    $wj = Start-Job { param($p, $a) & $p @a 2>&1 } -ArgumentList $podman, (@('run', '--name', $w) + $mount + @('-w', '/app', $img, 'sh', '/app/watchers/start.sh'))
    function Get-WLog { @(Receive-Job $wj -Keep) -join "`n" }
    $ready = Wait-Until 90 { $l = Get-WLog; ($l -match 'READY native') -and ($l -match 'READY poll') -and ($l -match 'RUN marker=initial') }
    $log0 = Get-WLog
    Log "watchers ready=$ready"
    if (-not $ready) { Check 'watchers-start' $false (($log0 -split "`n" | Select-Object -Last 6) -join ' / ') }
    else {
      Start-Sleep 3
      $src = if ($true) { "$app\src\index.js" }
      # One edit round: $edit does the write, then each watcher gets up to 15 s; returns latency in s per watcher or $null.
      function Test-Watchers([string]$marker, [scriptblock]$edit) {
        $before = Get-WLog
        $cn = [regex]::Matches($before, 'EVT native').Count; $cp = [regex]::Matches($before, 'EVT poll').Count
        $t0 = Get-Date
        & $edit
        $lat = @{ node = $null; native = $null; poll = $null }
        while (((Get-Date) - $t0).TotalSeconds -lt 15 -and ($lat.Values | Where-Object { $null -eq $_ }).Count -gt 0) {
          $l = Get-WLog
          $s = [math]::Round(((Get-Date) - $t0).TotalSeconds, 1)
          if ($null -eq $lat.node -and $l -match "RUN marker=$marker") { $lat.node = $s }
          if ($null -eq $lat.native -and [regex]::Matches($l, 'EVT native').Count -gt $cn) { $lat.native = $s }
          if ($null -eq $lat.poll -and [regex]::Matches($l, 'EVT poll').Count -gt $cp) { $lat.poll = $s }
          Start-Sleep -Milliseconds 300
        }
        $lat
      }
      function Fmt($x) { if ($null -eq $x) { 'not seen in 15 s' } else { "seen after $x s" } }
      $win = 'win' + [guid]::NewGuid().ToString('N').Substring(0, 6)
      $lat = Test-Watchers $win { (Get-Content -Raw $src) -replace 'MARKER:\S+', "MARKER:$win" | Set-Content -NoNewline -Encoding utf8NoBOM $src }
      Check 'watch-node-sees-windows-edit' ($null -ne $lat.node) "node --watch restart $(Fmt $lat.node)"
      Check 'watch-chokidar-native-sees-windows-edit' ($null -ne $lat.native) "inotify-style event $(Fmt $lat.native)"
      Check 'watch-chokidar-polling-sees-windows-edit' ($null -ne $lat.poll) "polling (500 ms) event $(Fmt $lat.poll)"
      Start-Sleep 2
      # Control: the edit comes from inside a container on the same share (in place, like an editor writing the file).
      $ctr = 'ctr' + [guid]::NewGuid().ToString('N').Substring(0, 6)
      $lat2 = Test-Watchers $ctr {
        & $podman exec $w node -e "const f='/app/src/index.js',fs=require('fs');fs.writeFileSync(f,fs.readFileSync(f,'utf8').replace(/MARKER:\S+/,'MARKER:$ctr'))" *> $null
      }
      Check 'watch-native-sees-container-edit' (($null -ne $lat2.node) -and ($null -ne $lat2.native)) "node --watch $(Fmt $lat2.node); chokidar native $(Fmt $lat2.native); polling $(Fmt $lat2.poll)"
    }
  } finally {
    if ($wj) { @(Receive-Job $wj -Keep) | Set-Content "$Out\node-watchers.log"; Stop-Job $wj; Remove-Job $wj -Force }
    & $podman rm -f $w *> $null
  }
}
