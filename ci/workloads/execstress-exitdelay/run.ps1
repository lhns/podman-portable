# execstress with exit_command_delay = 10 instead of Podman's 300 s: each exec's conmon then lives 10 s after its process
# instead of 5 minutes before running `podman container cleanup`. Both arms of the first stress (50440622538, 50440631621)
# slowed from the first minute and wedged about 5 minutes in, the exit delay. The drop-in goes to the config folder (ADR 0022).
$cfg = "$env:LOCALAPPDATA\podman-portable\instances\default\config\containers\containers.conf.d"
New-Item -ItemType Directory -Force $cfg | Out-Null
"[engine]`nexit_command_delay = 10" | Set-Content "$cfg\90-execstress.conf"
Check 'engine-restart-exit-delay-10' (Restart-Engine) "drop-in $cfg\90-execstress.conf"
$WorkloadDir = Join-Path (Split-Path $WorkloadDir) 'execstress'
. (Join-Path $WorkloadDir 'run.ps1')
