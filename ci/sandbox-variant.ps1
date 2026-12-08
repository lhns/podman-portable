<#
.SYNOPSIS
  Evidence runs with another stub sandbox variant (gvisor-windows WINSTUB_SANDBOX, ADR 0040 and 0050), run as the runner's
  admin. Without a variant (the workflows' `sandbox` input, $env:SANDBOX_VARIANT) it does nothing: the default stays lockdown.
  -Set, before run-as-standard-user.ps1: makes WINSTUB_SANDBOX a machine environment variable. The standard user's processes
  get it (CreateProcessWithLogonW builds their environment from the profile and the machine's variables), and the launcher
  hands its environment to runsc.exe (engine_windows.go).
  -Check, after the test: every engine log of the CI users (engine-*.err) that names a variant names this one, and at least
  one does, so a green run proves which variant ran.
.PARAMETER Roots  more LOCALAPPDATA folders to search (a test that moves its data folder)
#>
param([switch]$Set, [switch]$Check, [string]$Variant = $env:SANDBOX_VARIANT, [string[]]$Roots = @())
if (-not $Variant) { 'sandbox-variant: default (lockdown)'; exit 0 }
if ($Set) {
  [Environment]::SetEnvironmentVariable('WINSTUB_SANDBOX', $Variant, 'Machine')
  "sandbox-variant: WINSTUB_SANDBOX=$Variant for the processes started from now on"
  exit 0
}
if (-not $Check) { throw 'give -Set or -Check' }
$Roots += Get-ChildItem "$env:SystemDrive\Users" -Directory -Filter 'ci-*' -Force -ErrorAction SilentlyContinue | ForEach-Object { Join-Path $_.FullName 'AppData\Local' }
$named = 0; $bad = 0
# No wildcard in the path: a wildcard path is globbed segment by segment, and the hidden AppData is skipped without -Force.
$logs = foreach ($r in $Roots) {
  $inst = Join-Path $r 'podman-portable\instances'
  "sandbox-variant: searching $inst (exists: $(Test-Path -LiteralPath $inst))" | Write-Host
  if (Test-Path -LiteralPath $inst) { Get-ChildItem -LiteralPath $inst -Recurse -Force -File -Filter 'engine-*.err' -ErrorAction SilentlyContinue }
}
foreach ($f in $logs) {
  $l = Select-String -LiteralPath $f.FullName -Pattern 'winstub: sandbox (\S+) mitigations' | Select-Object -First 1
  if (-not $l) { "sandbox-variant: $($f.FullName): no variant line"; continue }
  $named++
  if ($l.Matches[0].Groups[1].Value -ne $Variant) { $bad++ }
  "sandbox-variant: $($f.FullName): $($l.Line.Trim())"
}
if ($bad -or -not $named) { "sandbox-variant: want $Variant in every engine log that names a variant ($named named, $bad other)"; exit 1 }
"sandbox-variant: $named engine logs ran $Variant"
