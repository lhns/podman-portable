<#
.SYNOPSIS
  Store check test (ADR 0016), run as a fresh standard user (run-as-standard-user.ps1): an image layer loses its diff folder
  (what v0.5 and v0.6 left behind when removing an image with directory links) and the marker is deleted; the next start must
  remove the damaged image and say so, `run` must pull it again, and a further start must print nothing and not check again.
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
  if ($script:failed -eq $false) { Write-Host 'store-check: ok' }
}
finally {
  Pp $Exe @('stop') | Out-Null
}
if ($script:failed) { exit 1 }
Write-Host 'store-check: OK'
exit 0
