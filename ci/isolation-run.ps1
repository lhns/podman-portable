<#
.SYNOPSIS
  Runs ci/isolation-test.ps1 as two fresh standard users at the same time: A in a background job, B in the foreground
  once A's engine is up. Fails if either side fails.
.PARAMETER Exe    podman-portable.exe with the payload embedded
.PARAMETER Docker docker.exe
#>
param([Parameter(Mandatory)][string]$Exe, [Parameter(Mandatory)][string]$Docker)
$ErrorActionPreference = 'Stop'
$repo = (Resolve-Path "$PSScriptRoot\..").Path
$dir = 'C:\iso'
New-Item -ItemType Directory -Force $dir | Out-Null
icacls $dir /grant 'Users:(OI)(CI)M' /Q | Out-Null
$pwsh = 'C:\Program Files\PowerShell\7\pwsh.exe'
function Test-Args([string]$role) { @('-NoProfile', '-File', "$repo\ci\isolation-test.ps1", '-Role', $role, '-Exe', $Exe, '-Docker', $Docker, '-Dir', $dir) }

$jobA = Start-Job -ArgumentList $repo, $pwsh, $dir, (Test-Args 'A'), (Split-Path $Exe) -ScriptBlock {
  param($repo, $pwsh, $dir, $testArgs, $exeDir)
  & "$repo\ci\run-as-standard-user.ps1" -Program $pwsh -Arguments $testArgs -GrantPath $exeDir, $repo -UserName ci-a -TimeoutSeconds 1800
  "A-EXIT $LASTEXITCODE"
}
$end = (Get-Date).AddMinutes(20)
while (-not (Test-Path "$dir\a.json") -and $jobA.State -eq 'Running' -and (Get-Date) -lt $end) { Receive-Job $jobA; Start-Sleep 3 }
if (-not (Test-Path "$dir\a.json")) { Receive-Job $jobA; throw 'A never published its engine' }

& "$repo\ci\run-as-standard-user.ps1" -Program $pwsh -Arguments (Test-Args 'B') -GrantPath (Split-Path $Exe), $repo -UserName ci-b -TimeoutSeconds 1800
$rcB = $LASTEXITCODE
Wait-Job $jobA -Timeout 600 | Out-Null
$outA = @(Receive-Job $jobA)
$outA | ForEach-Object { Write-Host $_ }
if ($rcB -ne 0) { throw "user B failed (exit $rcB)" }
if ($outA[-1] -ne 'A-EXIT 0') { throw 'user A failed' }
Write-Host 'isolation: both users passed'
