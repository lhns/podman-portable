# Out of scope, recorded as info only (expected to fail, nothing is done to make it work): docker-in-docker and systemd as PID 1.
$Gated = @()
$dindImg = 'docker.io/library/docker:27.3.1-dind@sha256:6ca9a6811085e2cf769cbac04bc47daf66629102990391caab7cf37426e939da'
$sysImg = 'docker.io/jrei/systemd-debian:12@sha256:b0efcfb5b7ca1359254a8370e28239f7d00d4a5cc65a154698e955c315440c11'
function Log-Tail([string]$name, [int]$n = 3) { ((& $podman logs --tail $n $name 2>&1 | Out-String).Trim() -replace '\s*[\r\n]+\s*', ' / ') }

# --- (a) docker-in-docker: --privileged, wait up to 90 s for the inner docker, then run hello-world inside
if (Pull $dindImg) {
  $ctr = 'wl-dind'
  try {
    & $podman rm -f $ctr *> $null
    $o = & $podman run -d --name $ctr --privileged $dindImg 2>&1 | Out-String
    $rc = $LASTEXITCODE
    $t = Get-Date; $box = @{ out = '' }
    $up = $rc -eq 0 -and (Wait-Until 90 {
        $box.out = (& $podman exec $ctr docker info --format '{{.ServerVersion}}' 2>&1 | Out-String).Trim()
        # docker info exits 0 with an error message while dockerd is not up, so the version is the signal
        if ($box.out -match '^\d+\.\d+') { $true } else { (& $podman inspect --format '{{.State.Running}}' $ctr 2>&1 | Out-String).Trim() -ne 'true' }
      })
    $up = $up -and $box.out -match '^\d+\.\d+'
    $secs = [int]((Get-Date) - $t).TotalSeconds
    $st = Ctr-State $ctr
    Result 'outofscope-dind-docker-info' $up "$(if ($rc -eq 0) { "inner docker info after $secs s: [$($box.out)]" } else { "run failed rc ${rc}: $($o.Trim())" }); container $st; dockerd log tail: [$(Log-Tail $ctr 5)]"
    if ($up) {
      $h = Invoke-Timed 180 @('exec', $ctr, 'docker', 'run', '--rm', 'hello-world')
      Result 'outofscope-dind-hello-world' ($h.Rc -eq 0 -and $h.Out -match 'Hello from Docker') "exit $($h.Rc) in $($h.Secs) s: [$(($h.Out -split '\r?\n' | Select-Object -Last 3) -join ' / ')]; container $(Ctr-State $ctr)"
    }
  } finally {
    & $podman rm -f $ctr *> $null
    Remove-Images @($dindImg)
  }
}

# --- (b) systemd as PID 1: with --privileged, then with only what the image needs (container=docker, tmpfs /run). No cgroup bind mount (not possible on Windows).
if (Pull $sysImg) {
  try {
    foreach ($v in 'privileged', 'default') {
      $extra = @(if ($v -eq 'privileged') { '--privileged' })  # @(): a bare string would splat as characters
      $ctr = "wl-systemd-${v}"
      & $podman rm -f $ctr *> $null
      $o = & $podman run -d --name $ctr @extra -e container=docker --tmpfs /run --tmpfs /run/lock $sysImg 2>&1 | Out-String
      $rc = $LASTEXITCODE
      $t = Get-Date; $box = @{ out = '' }
      # 60 s for systemd to finish booting (running or degraded), or until the container is gone
      if ($rc -eq 0) {
        Wait-Until 60 {
          $box.out = (& $podman exec $ctr systemctl is-system-running 2>&1 | Out-String).Trim()
          if ($box.out -match '^(running|degraded)$') { $true } else { (& $podman inspect --format '{{.State.Running}}' $ctr 2>&1 | Out-String).Trim() -ne 'true' }
        } | Out-Null
      }
      $secs = [int]((Get-Date) - $t).TotalSeconds
      $st = Ctr-State $ctr
      Result "outofscope-systemd-${v}" ($rc -eq 0 -and $box.out -match '^(running|degraded)$') "$(if ($rc -eq 0) { "systemctl is-system-running after $secs s: [$($box.out -replace '\s*[\r\n]+\s*', ' / ')]" } else { "run failed rc ${rc}: $($o.Trim())" }); container $st; log tail: [$(Log-Tail $ctr 5)]"
      & $podman rm -f $ctr *> $null
    }
  } finally {
    & $podman rm -f wl-systemd-privileged wl-systemd-default *> $null
    Remove-Images @($sysImg)
  }
}
