# Probe (branch adr-memory-limit only, removed after): job CPU weights on plain Windows processes (the engine idles meanwhile).
& $podman stop --all *> $null
$o = & pwsh -NoProfile -File "$PSScriptRoot\probe.ps1" 2>&1 | Out-String
$o | Set-Content "$Out\jobweight.txt"
foreach ($l in ($o -split "`r?`n" | Where-Object { $_.Trim() })) { Skip 'jw' $l }
