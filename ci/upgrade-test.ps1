<#
.SYNOPSIS
  Upgrade test (ADR 0009), run as a fresh standard user (run-as-standard-user.ps1): the previous release is installed and started
  with a shared folder, makes an image, a volume and a stopped container; then this build's `upgrade` runs. Afterwards: one
  engine, the new version, the share and all data still there, the old version folder gone, the installed copies replaced.
  When this build is a release version above the old one, a running container first makes `start` refuse.
.PARAMETER New  this build's podman-portable.exe
.PARAMETER Old  the previous release's exe
#>
param([Parameter(Mandatory)][string]$New, [Parameter(Mandatory)][string]$Old, [string]$OldVersion = 'v0.4.0')
$ErrorActionPreference = 'Continue'
$img = 'mirror.gcr.io/library/alpine:3.20'
$script:failed = $false
function Fail([string]$m) { Write-Host "upgrade: FAIL: $m"; $script:failed = $true }
function Step([string]$m) { Write-Host "upgrade: --- $m" }
function Pp([string]$exe, [string[]]$a) { $o = (& $exe @a 2>&1 | Out-String); Write-Host $o.TrimEnd(); $o }
function Engines { @(Get-CimInstance Win32_Process -Filter "Name='runsc.exe'" | Where-Object { $_.CommandLine -match 'podman-portable-default' -and $_.CommandLine -match ' run ' }) }

# v0.4.0 has no --version; the old version is named by the caller.
$oldv = $OldVersion; $newv = (& $New --version | Out-String).Trim()
Write-Host "upgrade: old $oldv, new $newv"
if ($oldv -eq $newv) { Fail 'old and new report the same version' }
$root = Join-Path $env:LOCALAPPDATA 'podman-portable'
$bin = Join-Path $root 'bin'
$share = Join-Path $env:USERPROFILE 'share'
$guestShare = '/mnt/' + $share.Substring(0, 1).ToLower() + $share.Substring(2).Replace('\', '/')
function Core([string]$v) { [version](($v -replace '^v', '') -replace '-.*$', '') }

try {
  Step 'previous release: install, start with a share, make data'
  $o = Pp $Old @('install'); if ($LASTEXITCODE -ne 0) { Fail 'old install' }
  New-Item -ItemType Directory -Force $share | Out-Null
  Set-Content -Path (Join-Path $share 'marker.txt') -Value 'marker'
  $o = Pp $Old @('start', '--share', $share); if ($LASTEXITCODE -ne 0) { Fail 'old start' }
  $pm = Join-Path $bin 'podman.exe'
  & $pm run --rm -v upvol:/data $img sh -c 'echo kept > /data/f'
  if ($LASTEXITCODE -ne 0) { Fail 'image and volume' }
  & $pm create --name upstopped $img echo hi | Out-Null
  if ($LASTEXITCODE -ne 0) { Fail 'create stopped container' }
  if (-not (Test-Path (Join-Path $root $oldv))) { Fail "old version folder $oldv missing" }

  if ($newv -match '^v\d+\.\d+\.\d+' -and (Core $newv) -gt (Core $oldv)) {
    Step 'a running container makes start from the newer exe refuse'
    & $pm run -d --name uprun $img sleep 600 | Out-Null
    if ($LASTEXITCODE -ne 0) { Fail 'run uprun' }
    $o = Pp $New @('start')
    if ($LASTEXITCODE -eq 0) { Fail 'start from the newer exe upgraded although a container runs' }
    if ($o -notmatch 'uprun' -or $o -notmatch 'upgrade') { Fail 'the refusal does not list the container and name upgrade' }
    $o = Pp $New @('status')
    if ($o -notmatch "version $([regex]::Escape($oldv))") { Fail 'the old engine is not running after the refusal' }
    & $pm rm -f uprun | Out-Null
  } else {
    Write-Host "upgrade: SKIP refusal test: $newv is not a release version above $oldv"
  }

  Step 'upgrade'
  $o = Pp $New @('upgrade'); if ($LASTEXITCODE -ne 0) { Fail 'upgrade' }
  if ((Engines).Count -ne 1) { Fail "$((Engines).Count) engines, want 1" }
  $o = Pp $New @('status')
  if ($o -notmatch "version $([regex]::Escape($newv))") { Fail "status does not show version $newv" }
  $o = (& $pm run --rm -v "${guestShare}:/s:ro" $img cat /s/marker.txt 2>&1 | Out-String)
  if ($o -notmatch 'marker') { Fail "the share is not mounted: $o" }
  if ((& $pm images --format '{{.Repository}}:{{.Tag}}' | Out-String) -notmatch 'alpine:3.20') { Fail 'image gone' }
  if ((& $pm volume ls --format '{{.Name}}' | Out-String) -notmatch '(?m)^upvol\s*$') { Fail 'volume gone' }
  if ((& $pm ps -a --format '{{.Names}}' | Out-String) -notmatch '(?m)^upstopped\s*$') { Fail 'stopped container gone' }
  if ((& $pm run --rm -v upvol:/data $img cat /data/f | Out-String).Trim() -ne 'kept') { Fail 'volume content gone' }
  if (Test-Path (Join-Path $root $oldv)) { Fail "old version folder $oldv is still there" }
  if (-not (Test-Path (Join-Path $root $newv))) { Fail 'new version folder missing' }
  $inst = Join-Path $bin 'podman-portable.exe'
  if ((& $inst --version | Out-String).Trim() -ne $newv) { Fail "installed podman-portable is not $newv" }
  if ((Get-FileHash $inst).Hash -ne (Get-FileHash $New).Hash) { Fail 'installed copy differs from the new build' }
  if ((Get-FileHash $pm).Hash -ne (Get-FileHash $New).Hash) { Fail 'installed podman differs from the new build' }
  Write-Host "upgrade: ok: upgraded $oldv to $newv"
}
finally {
  Pp $New @('stop') | Out-Null
}
if ($script:failed) { exit 1 }
Write-Host 'upgrade: OK'
exit 0
