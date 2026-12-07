# Helpers of the Windows test scripts, dot-sourced after the script sets $script:Tag (the prefix of its output lines).
$script:failed = $false
function Fail([string]$m) { Write-Host "${script:Tag}: FAIL: $m"; $script:failed = $true }
function Step([string]$m) { Write-Host "${script:Tag}: --- $m" }
# Runs the launcher, echoes its output, returns the output as one string; $LASTEXITCODE is the exit code.
function Pp([string]$exe, [string[]]$a) { $o = (& $exe @a 2>&1 | Out-String); Write-Host $o.TrimEnd(); $o }
# The engines on the machine: runsc.exe running the sandbox of an instance named default (any user's).
function Engines { @(Get-CimInstance Win32_Process -Filter "Name='runsc.exe'" | Where-Object { $_.CommandLine -match 'podman-portable-default' -and $_.CommandLine -match ' run ' }) }
# The arguments of the `podman system connection add ...` line that `status` prints.
function ConnectionArgs([string]$status) {
  ($status -split [Environment]::NewLine | Where-Object { $_ -match '^\s*podman:' } | Select-Object -First 1) -replace '^\s*podman:\s*podman ', ''
}
# The engine settings of a test mode (gvisor-windows ADR 0020); the launcher passes its environment on to runsc.exe. $Also lists
# modes that leave the settings alone (e.g. default).
function Set-StubMode([string]$Mode, [string[]]$Also = @()) {
  switch ($Mode) {
    'native' { $env:WINSTUB_FSMODE = 'native' }
    'rewrite' { $env:WINSTUB_FSMODE = 'rewrite' }
    'rewrite-fxsave' { $env:WINSTUB_FSMODE = 'rewrite'; $env:WINSTUB_FPMODE = 'fxsave' }
    default { if ($Also -notcontains $Mode) { throw "unknown mode $Mode" } }
  }
}
# Host commit charge in MB (total virtual memory in use).
function Get-CommitMb { $o = Get-CimInstance Win32_OperatingSystem; [math]::Round(([double]$o.TotalVirtualMemorySize - $o.FreeVirtualMemory) / 1024, 0) }
