<#
.SYNOPSIS
  Store check test (ADR 0016, ADR 0019), run as a fresh standard user (run-as-standard-user.ps1): an image layer loses its diff folder
  (what v0.5 and v0.6 left behind when removing an image with directory links) and the marker is deleted; the next start must
  remove the damaged image and say so, `run` must pull it again, and a further start must print nothing and not check again.
  Then, with the marker in place, a regular file of an image layer is deleted on the host while the engine is stopped (what a Temp
  cleaner does): the next start must notice, remove the image and say so. Last, a data folder under Temp gets the Temp warning.
.PARAMETER Exe  this build's podman-portable.exe
#>
param([Parameter(Mandatory)][string]$Exe)
$ErrorActionPreference = 'Continue'
$img = 'mirror.gcr.io/library/alpine:3.20'
$script:Tag = 'store-check'
. "$PSScriptRoot\common.ps1"
$data = Join-Path $env:LOCALAPPDATA 'podman-portable\instances\default'
$storage = Join-Path $data 'storage\storage'
$marker = Join-Path $data 'store-check-v1'
$pm = Join-Path $env:LOCALAPPDATA 'podman-portable\bin\podman.exe'

try {
  Step 'install, start, pull'
  $o = Pp $Exe @('install'); if ($LASTEXITCODE -ne 0) { Fail 'install' }
  $o = Pp $Exe @('start'); if ($LASTEXITCODE -ne 0) { Fail 'start' }
  & $pm pull -q $img | Out-Null
  if ($LASTEXITCODE -ne 0) { Fail 'pull' }
  $o = Pp $Exe @('stop')

  Step 'damage the layer: remove its diff folder, delete the marker'
  $layers = @((Get-Content -Raw "$storage\overlay-layers\layers.json" | ConvertFrom-Json) | ForEach-Object { $_ })
  if ($layers.Count -lt 1) { Fail 'no layer in layers.json' }
  foreach ($l in $layers) { Remove-Item -LiteralPath "$storage\overlay\$($l.id)\diff" -Recurse -Force -ErrorAction Continue }
  Remove-Item -LiteralPath $marker -Force -ErrorAction SilentlyContinue

  Step 'start: the damaged image is removed and reported'
  $sw = [Diagnostics.Stopwatch]::StartNew()
  $o = Pp $Exe @('start'); if ($LASTEXITCODE -ne 0) { Fail 'start after the damage' }
  Write-Host "store-check: start took $([int]$sw.Elapsed.TotalSeconds) s"
  if ($o -notmatch 'removed damaged image .*alpine') { Fail 'start did not report the removed image' }
  if (-not (Test-Path $marker)) { Fail 'no marker after the check' }
  if ((& $pm images --format '{{.Repository}}:{{.Tag}}' | Out-String) -match 'alpine') { Fail 'the damaged image is still listed' }

  Step 'the image can be pulled and run again'
  $o = (& $pm run --rm $img echo ok 2>&1 | Out-String)
  if ($o -notmatch '(?m)^ok\s*$') { Fail "run after the repair: $o" }

  Step 'a further start prints nothing and does not check again'
  $stamp = (Get-Item $marker).LastWriteTimeUtc
  $o = Pp $Exe @('stop')
  Start-Sleep -Seconds 2
  $o = Pp $Exe @('start'); if ($LASTEXITCODE -ne 0) { Fail 'second start' }
  if ($o -match 'damaged|store check') { Fail 'the second start printed a store check line' }
  if ((Get-Item $marker).LastWriteTimeUtc -ne $stamp) { Fail 'the marker was written again' }

  Step 'a file of an image layer deleted from outside, marker present: the next start removes the image'
  $o = Pp $Exe @('stop')
  $hit = @(Get-ChildItem -Path "$storage\overlay\*\diff\etc\alpine-release" -ErrorAction SilentlyContinue)
  if ($hit.Count -lt 1) { Fail 'alpine-release not found in a layer diff' }
  else {
    Start-Sleep -Seconds 2
    Remove-Item -LiteralPath $hit[0].FullName -Force
    $stamp = (Get-Item $marker).LastWriteTimeUtc
    $o = Pp $Exe @('start'); if ($LASTEXITCODE -ne 0) { Fail 'start after the outside deletion' }
    if ($o -notmatch 'removed damaged image .*alpine') { Fail 'start did not report the image with the deleted file' }
    & $pm image exists $img
    if ($LASTEXITCODE -eq 0) { Fail 'the image with the deleted file still exists' }
    if ((Get-Item $marker).LastWriteTimeUtc -eq $stamp) { Fail 'the marker was not rewritten after the check' }
    Step 'and a start after that is quiet again'
    $o = Pp $Exe @('stop')
    $o = Pp $Exe @('start'); if ($LASTEXITCODE -ne 0) { Fail 'start after the second repair' }
    if ($o -match 'damaged|store check') { Fail 'a start without outside changes printed a store check line' }
  }

  Step 'the Temp warning: only for a data folder under Temp'
  if ($o -match 'inside the Temp folder') { Fail 'the data folder is outside Temp but the warning was printed' }
  $o = Pp $Exe @('stop')
  $realLocal = $env:LOCALAPPDATA
  $env:LOCALAPPDATA = Join-Path $env:TEMP 'pp-temp-warning'
  try {
    $o = Pp $Exe @('start'); if ($LASTEXITCODE -ne 0) { Fail 'start with the data folder under Temp' }
    if ($o -notmatch 'inside the Temp folder') { Fail 'no Temp warning for a data folder under Temp' }
    $o = Pp $Exe @('stop')
  }
  finally { $env:LOCALAPPDATA = $realLocal }
  if ($script:failed -eq $false) { Write-Host 'store-check: ok' }
}
finally {
  Pp $Exe @('stop') | Out-Null
}
if ($script:failed) { exit 1 }
Write-Host 'store-check: OK'
exit 0
