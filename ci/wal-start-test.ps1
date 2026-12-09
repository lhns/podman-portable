<#
.SYNOPSIS
  ADR 0018, run as a fresh standard user: -Rounds engine starts, each on a new data folder (a new state DB), so the engine's
  first podman processes (the service and the healthcheck loop) open a new database together. Every start must answer and no
  engine log may say "database is locked". Appends to <Out>\wal-flush.md.
#>
param([Parameter(Mandatory)][string]$Exe, [Parameter(Mandatory)][string]$Work, [Parameter(Mandatory)][string]$Out, [int]$Rounds = 12)
$ErrorActionPreference = 'Continue'
$script:Tag = 'walstart'
. "$PSScriptRoot\common.ps1"
$ok = 0; $locked = 0; $notes = @()
for ($i = 1; $i -le $Rounds; $i++) {
  $d = Join-Path $Work "start$i"
  if (Test-Path $d) { Remove-Item $d -Recurse -Force -ErrorAction Continue }
  New-Item -ItemType Directory -Force $d | Out-Null
  $env:LOCALAPPDATA = $d
  Step "fresh-store start $i"
  $null = Pp $Exe @('install')
  $null = Pp $Exe @('start'); $rc = $LASTEXITCODE
  $logs = "$d\podman-portable\instances\default\logs"
  $lk = @(Get-ChildItem $logs -Filter 'engine-*.err' -ErrorAction SilentlyContinue | Select-String -Pattern 'database is locked' -SimpleMatch)
  if ($rc -eq 0) { $ok++ } else { $notes += "start $i exit $rc" }
  if ($lk.Count) { $locked++; $notes += "start ${i}: $($lk[0].Line.Trim())" }
  $null = Pp $Exe @('stop')
}
$md = @('', '### Fresh-store engine starts', '', "- $ok of $Rounds starts answered; $locked engine logs with ""database is locked""")
$md += $notes | ForEach-Object { "- $_" }
$verdict = if ($ok -eq $Rounds -and $locked -eq 0) { 'PASS' } else { 'FAIL' }
$md += "- verdict: $verdict"
$md | Add-Content "$Out\wal-flush.md"
$md | Write-Host
if ($verdict -ne 'PASS') { exit 1 }
