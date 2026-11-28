# Temporary probe (run as a standard user): which --url forms does the stock podman client accept for the engine's socket,
# from which current drive, and does a Windows bind mount work through them.
param([Parameter(Mandatory)][string]$Zip, [Parameter(Mandatory)][string]$Podman)
$ErrorActionPreference = 'Continue'
$dest = Join-Path $env:USERPROFILE 'zipdir'
Add-Type -AssemblyName System.IO.Compression.FileSystem
[IO.Compression.ZipFile]::ExtractToDirectory($Zip, $dest)
$share = Join-Path $env:USERPROFILE 'share'; New-Item -ItemType Directory -Force $share | Out-Null
[IO.File]::WriteAllText("$share\h.txt", "from-host`n")
$eng = Join-Path $dest 'podman-engine.ps1'
& powershell.exe -NoProfile -ExecutionPolicy Bypass -File $eng start -Share $share -Podman $Podman
$sock = (Get-Content (Join-Path $env:LOCALAPPDATA 'gvisor-windows\engine\sock.path')).Trim()
$sockDir = Split-Path $sock
& subst X: $sockDir
"sock=$sock; X: -> $sockDir"; Get-PSDrive -PSProvider FileSystem | ForEach-Object { "drive $($_.Name) $($_.Root)" }
$fwd = $sock -replace '\', '/'                    # C:/Users/...
$noDrive = $fwd -replace '^[A-Za-z]:', ''          # /Users/...
$xs = 'X:/podman.sock'
$forms = [ordered]@{
  'npipe'            = 'npipe:////./pipe/podman-gvisor'
  'unix-nodrive'     = "unix://$noDrive"
  'unix-C:'          = "unix:///$fwd"
  'unix-dotdev-C:'   = "unix:////./$fwd"
  'unix-qmark-C:'    = "unix:////?/$fwd"
  'unix-X:'          = "unix:///$xs"
  'unix-dotdev-X:'   = "unix:////./$xs"
  'unix-hostdrive-C' = "unix://$fwd"
}
$table = @()
foreach ($cwd in 'C:\', 'X:\') {
  Set-Location $cwd
  foreach ($k in $forms.Keys) {
    $u = $forms[$k]
    $o = & $Podman --url $u version --format '{{.Server.Version}}' 2>&1 | Out-String
    $ok = ($LASTEXITCODE -eq 0)
    $mount = ''
    if ($ok) { $m = & $Podman --url $u run --rm -v "${share}:/w" mirror.gcr.io/library/alpine:3.20 cat /w/h.txt 2>&1 | Out-String; $mount = if ($LASTEXITCODE -eq 0 -and $m -match 'from-host') { 'mount-ok' } else { "mount-FAIL: $($m.Trim())" } }
    $line = "PROBE cwd=$cwd form=$k url=$u ok=$ok $($o.Trim() -replace '\s+', ' ') $mount"
    Write-Host $line
  }
}
Set-Location C:\
& powershell.exe -NoProfile -ExecutionPolicy Bypass -File $eng stop
& subst X: /D
exit 0
