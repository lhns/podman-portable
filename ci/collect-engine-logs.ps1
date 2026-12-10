<#
.SYNOPSIS
  For the artifact of a failed job, run as the runner's admin after run-as-standard-user.ps1: copies the engine folder of each
  standard CI user (logs, including a RUNSC_HANG_DUMP file, bundle\config.json and engine.json; not the store, not the socket)
  to -Out\<profile folder> and prints the tail of each log. The profile outlives the removed user, and this runs even when the
  test script was killed at its timeout before its own cleanup.
.PARAMETER Out    folder for the copies
.PARAMETER Users  wildcard of the users' profile folders below C:\Users (ci-std; ci-? for the two isolation users)
.PARAMETER LocalAppData  a LOCALAPPDATA the test set for its user (the proxy job: C:\px\home); copied to -Out\localappdata
#>
param([Parameter(Mandatory)][string]$Out, [string]$Users = 'ci-std', [string]$LocalAppData = '')
New-Item -ItemType Directory -Force $Out | Out-Null
$homes = @(Get-ChildItem "$env:SystemDrive\Users" -Directory -Filter $Users -Force -ErrorAction SilentlyContinue | ForEach-Object { @{ Name = $_.Name; Local = Join-Path $_.FullName 'AppData\Local' } })
if ($LocalAppData) { $homes += @{ Name = 'localappdata'; Local = $LocalAppData } }
foreach ($p in $homes) {
  $inst = Join-Path $p.Local 'podman-portable\instances\default'
  if (-not (Test-Path $inst)) { "collect-engine-logs: no engine folder in $($p.Local)"; continue }
  $dst = New-Item -ItemType Directory -Force (Join-Path $Out $p.Name)
  foreach ($n in 'logs', 'bundle', 'engine.json') {
    if (Test-Path "$inst\$n") { Copy-Item "$inst\$n" $dst -Recurse -Force -ErrorAction Continue }
  }
}
Get-ChildItem $Out -Recurse -File | ForEach-Object { "--- $($_.FullName)"; Get-Content $_.FullName -Tail 40 }
