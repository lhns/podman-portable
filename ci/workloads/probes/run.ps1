# Small engine probes with one-line repros: logs of detached containers, TCP connect to loopback inside a container.
$img = 'docker.io/library/alpine:3.20'
if (Pull $img) {
  # --- podman logs of a detached container, per log driver and order, polled for 10 s, also after exit
  function Test-Logs([string]$driver) {
    $c = 'wl-logprobe'
    try {
      & $podman rm -f $c *> $null
      $da = if ($driver) { @('--log-driver', $driver) } else { @() }
      & $podman run -d --name $c @da $img sh -c 'echo hello-from-detached; sleep 4' *> $null
      $box = @{ l = '' }
      $live = Wait-Until 10 { $box.l = (& $podman logs $c 2>&1 | Out-String).Trim(); $box.l -match 'hello-from-detached' }
      $cfg = (& $podman inspect --format '{{.HostConfig.LogConfig.Type}} path={{.HostConfig.LogConfig.Path}}' $c 2>&1 | Out-String).Trim()
      & $podman wait $c *> $null
      $after = (& $podman logs $c 2>&1 | Out-String).Trim()
      [pscustomobject]@{ Ok = [bool]$live; Text = "$(if ($driver) { $driver } else { 'default' }): running=$(if ($live) { 'line seen' } else { "empty [$($box.l)]" }), after exit=[$after], config [$cfg]" }
    } finally { & $podman rm -f $c *> $null }
  }
  $r = @(); foreach ($d in '', 'json-file', 'k8s-file', 'json-file', '') { $r += Test-Logs $d }
  $drv = (& $podman info --format '{{.Host.LogDriver}}' 2>&1 | Out-String).Trim()
  Check 'detached-container-logs' (-not ($r | Where-Object { -not $_.Ok })) "host log driver [$drv]; $(($r | ForEach-Object { $_.Text }) -join ' | ')"

  # --- a TCP connect to 127.0.0.1 inside one container (no MariaDB involved)
  $o = & $podman run --rm $img sh -c 'nc -l -p 9000 >/dev/null & sleep 1; s=$(date +%s); nc -z -w 20 127.0.0.1 9000; echo "rc=$? secs=$(( $(date +%s) - s ))"; nc -z -w 5 127.0.0.1 9001; echo "closed-port rc=$? secs=$(( $(date +%s) - s ))"' 2>&1 | Out-String
  $o = $o.Trim()
  Check 'loopback-tcp-connect' ($o -match 'rc=0 secs=[0-4]\b') "[$($o -replace '\s+', ' ')]; repro: podman run --rm alpine sh -c 'nc -l -p 9000 & sleep 1; time nc -z 127.0.0.1 9000'"

  # --- which containers.conf files does the engine root carry? (host log driver says journald, our conf says k8s-file)
  $imgFile = "$WorkloadDir\..\..\..\engine\IMAGE"
  $engImg = if (Test-Path $imgFile) { (Get-Content $imgFile -TotalCount 1).Trim() } else { '' }
  if ($engImg -and (Pull $engImg)) {
    $o = & $podman run --rm $engImg sh -c 'ls -la /etc/containers /etc/containers/containers.conf.d /usr/share/containers /usr/share/containers/containers.conf.d 2>&1; grep -rn "log_driver\|events_logger" /etc/containers /usr/share/containers 2>&1' 2>&1 | Out-String
    $o | Set-Content "$Out\engine-image-conf.txt"
    $g = ($o -split "`n" | Where-Object { $_ -match 'log_driver|events_logger' }) -join ' / '
    Skip 'engine-image-conf' "log settings in the engine image ($engImg): $g (full listing in engine-image-conf.txt)"
  } else { Skip 'engine-image-conf' "engine image [$engImg] not pulled or engine/IMAGE not readable" }
}
