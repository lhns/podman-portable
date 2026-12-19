# execstress with keyring = false, the v0.8.0 engine's setting (ADR 0023 turned the session keyring per container and exec
# back on): is the keyring the hang's cause? The drop-in goes to the config folder (ADR 0022) and the engine is restarted.
$cfg = "$env:LOCALAPPDATA\podman-portable\instances\default\config\containers\containers.conf.d"
New-Item -ItemType Directory -Force $cfg | Out-Null
"[containers]`nkeyring = false" | Set-Content "$cfg\90-execstress.conf"
Check 'engine-restart-keyring-off' (Restart-Engine) "drop-in $cfg\90-execstress.conf"
$WorkloadDir = Join-Path (Split-Path $WorkloadDir) 'execstress'
. (Join-Path $WorkloadDir 'run.ps1')
