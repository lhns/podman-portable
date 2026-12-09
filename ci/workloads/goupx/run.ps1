# Go + UPX: build an image whose stage 1 compiles a Go program, packs it with `upx --best --lzma` and runs it in a RUN step;
# then run the final image (the packed binary copied into debian-slim). Then the repros of dpkg replacing an in-use library
# (node engine-dpkg-inuse-lib) and of the store it left wedged (engine-win-store-stale-tempdir).
# Gated: the repros of nodes engine-dpkg-inuse-lib and engine-win-store-stale-tempdir (fixed: gvisor-windows store-wedge, ADR 0020).
$Gated = @('goupx-mapped-replace-run', 'goupx-mapped-replace-build', 'goupx-repro-hardlink', 'goupx-repro-apt-upgrade',
  'store-usable-after-mapped-replace-run', 'store-usable-after-mapped-replace-build', 'store-usable-after-apt-upgrade', 'store-stale-tempdir-recovery')
$goImg = 'docker.io/library/golang:1.23.12-bookworm@sha256:167053a2bb901972bf2c1611f8f52c44d5fe7e762e5cab213708d82c421614db'
$debImg = 'docker.io/library/debian:12.15-slim@sha256:e67eeead736ff7bbe258ef088bff683635c561b1fcfefad0806c1df4ab49ce0e'
$tag = 'localhost/wl-goupx:1'
$ctr = 'wl-goupx'
# The overlay driver's tempdirs as the host sees them (the instance's storage folder is /var/lib/containers in the engine).
$home_ = if ($IsLinux) { "$HOME/.local/share/podman-portable" } else { "$env:LOCALAPPDATA\podman-portable" }
$storeTmp = Join-Path $home_ instances default storage storage overlay tempdirs

# The files below the store's tempdirs: name, attributes, and whether the host can open them (a delete-pending file cannot).
function Show-Tempdirs {
  foreach ($x in @(Get-ChildItem -LiteralPath $storeTmp -Recurse -Force -ErrorAction SilentlyContinue)) {
    $o = ''
    if (-not $x.PSIsContainer) {
      try { $s = [IO.File]::Open($x.FullName, 'Open', 'Read', 'ReadWrite, Delete'); $s.Close(); $o = 'opens' } catch { $o = "open: $($_.Exception.InnerException.Message ?? $_.Exception.Message)" }
    }
    "  $($x.FullName.Substring($storeTmp.Length)) [$($x.Attributes)] $o"
  }
}

# Test-StoreAfter <what>: after a repro, is the store usable? If not (round 3: "recover stale temp dirs ... directory not
# empty" on every call), records what is left in the tempdirs with the engine running and after a stop, deletes it from the
# host (recording what the host could not delete) and starts the engine again, so the next repro starts on a usable store.
function Test-StoreAfter([string]$what) {
  $i = Invoke-Timed 60 @('info')
  $ok = $i.Rc -eq 0
  if (-not $ok -and $Mode -ne 'stock') {
    $f = Join-Path $Out "wedge-$what.txt"
    @("podman info exit $($i.Rc): $($i.Out)", "--- tempdirs, engine running") + @(Show-Tempdirs) | Set-Content $f
    & $Exe stop | Out-Host
    @('--- tempdirs, engine stopped') + @(Show-Tempdirs) | Add-Content $f
    $(foreach ($x in @(Get-ChildItem -LiteralPath $storeTmp -Force -ErrorAction SilentlyContinue)) {
      try { Remove-Item -LiteralPath $x.FullName -Recurse -Force -ErrorAction Stop; "deleted $($x.Name)" } catch { "delete $($x.Name): $_" }
    }) | Add-Content $f
    $up = Restart-Engine
    "engine up again: $up" | Add-Content $f
  }
  Result "store-usable-after-$what" $ok "podman info exit $($i.Rc)$(if (-not $ok) { ": $(($i.Out -split '\r?\n' | Select-Object -Last 3) -join ' / ') (wedge-$what.txt)" })"
}

# Pull the bases first (retries, INFRA on a registry failure) so a build failure is the engine's.
$p1 = Pull $goImg; $p2 = Pull $debImg
if ($p1 -and $p2) {
  try {
    $b = Invoke-Timed 480 @('build', '--no-cache', '-t', $tag, '-f', "$WorkloadDir/Containerfile", $WorkloadDir)
    $marker = $b.Out -match 'UPX-RUN-IN-BUILD GOUPX sum=12390 '
    $built = $b.Rc -eq 0
    if (-not $built) { $b.Out | Set-Content "$Out/goupx-build.log" }
    $last = ($b.Out -split '\r?\n' | Where-Object { $_.Trim() } | Select-Object -Last 3) -join ' / '
    # BuildKit (stock docker) may hide the RUN output, so the marker is only noted; a failing RUN fails the build anyway.
    $steps = (@('GO-BUILD-OK', 'UPX-PACK-OK', 'UPX-TEST-OK', 'UPX-RUN-IN-BUILD') | Where-Object { $b.Out -match "(?m)^$_" }) -join ','  # at line start: the step headers echo the markers too
    Result 'goupx-build' $built "exit $($b.Rc) in $($b.Secs) s; steps done (markers): [$steps]; RUN marker in the build output: $marker; last lines: [$last]"
    if ($built) {
      & $podman rm -f $ctr *> $null
      $r = Invoke-Timed 120 @('run', '--rm', '--name', $ctr, $tag)
      Result 'goupx-run' ($r.Rc -eq 0 -and $r.Out -match 'GOUPX sum=12390 go=go1\.23') "exit $($r.Rc) in $($r.Secs) s: [$($r.Out)]; expected sum 12390"
    }
    # dpkg's replacement of a mapped library without apt (mapped-replace.sh), in podman run and as a build step. Every step
    # must succeed and the mapping keep the old bytes.
    $replaceOk = { param($o) $o -match 'REPLACE-DONE' -and $o -notmatch 'STEP \S+ rc=[1-9]' -and $o -notmatch 'same=False|lzma=False' -and ([regex]::Matches($o, '(?m)^MAP ').Count -eq 3) }
    $x = Run-ShTimed 300 $goImg "$WorkloadDir/mapped-replace.sh" @('--name', 'wl-goupx-repro')
    & $podman rm -f wl-goupx-repro *> $null
    $m = ($x.Out -split '\r?\n' | Where-Object { $_ -match '^(FILE|STEP|MAP|REPLACE)|rror|panic' } | Select-Object -First 12) -join ' / '
    Result 'goupx-mapped-replace-run' (& $replaceOk $x.Out) "exit $($x.Rc) in $($x.Secs) s: [$m]"
    Test-StoreAfter 'mapped-replace-run'
    $x = Invoke-Timed 300 @('build', '--no-cache', '-t', 'localhost/wl-goupx-replace:1', '-f', "$WorkloadDir/Containerfile.replace", $WorkloadDir)
    $m = ($x.Out -split '\r?\n' | Where-Object { $_ -match '^(FILE|STEP|MAP|REPLACE)|rror|panic' } | Select-Object -First 12) -join ' / '
    # Stock docker (BuildKit) prints no RUN output here (even with BUILDKIT_PROGRESS=plain, workloads 48397593295), so its
    # column is info only: the check reads the steps from that output.
    if ($Mode -eq 'stock') { Skip 'goupx-mapped-replace-build' "stock: BuildKit hides the RUN output the check reads; exit $($x.Rc) in $($x.Secs) s" }
    else { Result 'goupx-mapped-replace-build' ($x.Rc -eq 0 -and (& $replaceOk $x.Out)) "exit $($x.Rc) in $($x.Secs) s: [$m]" }
    Test-StoreAfter 'mapped-replace-build'
    # Round 2's failure with apt itself: hard links first, then the apt upgrade.
    foreach ($u in '0', '1') {
      $x = Run-ShTimed 300 $goImg "$WorkloadDir/repro.sh" @('--name', 'wl-goupx-repro', '-e', "UPGRADE=$u")
      & $podman rm -f wl-goupx-repro *> $null
      $m = ($x.Out -split '\r?\n' | Where-Object { $_ -match '^(LINK|APT)|rror|nable|such' } | Select-Object -First 16) -join ' / '
      if ($u -eq '0') { Result 'goupx-repro-hardlink' ($x.Out -match 'LINK-LOWER rc=0' -and $x.Out -match 'LINK-UPPER rc=0') "exit $($x.Rc): [$m]" }
      else { Result 'goupx-repro-apt-upgrade' ($x.Out -match 'APT-UPGRADE rc=0') "exit $($x.Rc) in $($x.Secs) s: [$m]"; Test-StoreAfter 'apt-upgrade' }
    }
  } finally {
    & $podman rm -f $ctr wl-goupx-repro *> $null
    Remove-Images @($tag, 'localhost/wl-goupx-replace:1', $goImg, $debImg)
    & $podman image prune -f *> $null
  }
}

# The recovery of a stale temp dir that cannot be removed (engine-win-store-stale-tempdir): with the engine stopped, a
# temp dir and its lock are planted in the tempdirs, one file held open without sharing (the engine cannot delete it) and
# one delete-pending (a classic delete while a handle is open: the name stays until the handle closes). The engine must
# start and answer anyway; once the handles are closed, the next start removes the dir. Windows only: on Linux the
# rootless engine can delete whatever its user owns.
if ($IsWindows -and $Mode -ne 'stock') {
  Add-Type -Namespace WlStale -Name K -MemberDefinition @'
[DllImport("kernel32.dll", SetLastError = true, CharSet = CharSet.Unicode)]
public static extern Microsoft.Win32.SafeHandles.SafeFileHandle CreateFileW(string name, uint access, uint share, IntPtr sa, uint disposition, uint flags, IntPtr template);
[DllImport("kernel32.dll", SetLastError = true)]
public static extern bool SetFileInformationByHandle(Microsoft.Win32.SafeHandles.SafeFileHandle h, int cls, ref byte info, uint size);
'@
  $id = 'wlstale'
  $dir = Join-Path $storeTmp "temp-dir-$id"; $lib = Join-Path $dir 'diff\usr\lib'
  & $Exe stop | Out-Host
  New-Item -ItemType Directory -Force $lib | Out-Null
  'held' | Set-Content (Join-Path $lib 'held.so'); 'pending' | Set-Content (Join-Path $lib 'pending.so')
  '' | Set-Content (Join-Path $storeTmp "lock-$id")
  $held = [IO.File]::Open((Join-Path $lib 'held.so'), 'Open', 'Read', 'None')
  # DELETE | FILE_READ_ATTRIBUTES, share all, OPEN_EXISTING; then FileDispositionInfo (class 4) = delete, the classic way.
  $pend = [WlStale.K]::CreateFileW((Join-Path $lib 'pending.so'), 0x10080, 7, [IntPtr]::Zero, 3, 0, [IntPtr]::Zero)
  $one = [byte]1
  $marked = (-not $pend.IsInvalid) -and [WlStale.K]::SetFileInformationByHandle($pend, 4, [ref]$one, 1)
  $before = (@(Show-Tempdirs) -join ' / ')
  & $Exe start --share $Share @shareHandles | Out-Host
  $i = Invoke-Timed 120 @('info', '--format', '{{.Store.GraphDriverName}}')
  $ok1 = $i.Rc -eq 0
  $held.Close(); $pend.Close()
  $up = Restart-Engine
  $left = @(Get-ChildItem -LiteralPath $storeTmp -Force -ErrorAction SilentlyContinue | Where-Object { $_.Name -like "*$id*" }).Name -join ','
  Result 'store-stale-tempdir-recovery' ($ok1 -and $up -and -not $left) "delete pending set: $marked; planted: [$before]; podman info with the files held: exit $($i.Rc) [$($i.Out -replace '\s+', ' ')]; after closing them and a restart: up $up, left in tempdirs: [$left]"
  if (-not $up -or $left) {
    & $Exe stop | Out-Host
    Get-ChildItem -LiteralPath $storeTmp -Force -ErrorAction SilentlyContinue | Where-Object { $_.Name -like "*$id*" } | Remove-Item -Recurse -Force -ErrorAction Continue
    Restart-Engine | Out-Null
  }
}
