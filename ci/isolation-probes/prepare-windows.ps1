# As the runner's admin, before the standard-user driver: the share with links out of it, and the folder they point at.
param([string]$Root = 'C:\iso', [string]$Outside = 'C:\isoout')
$ErrorActionPreference = 'Stop'
$share = "$Root\share"
New-Item -ItemType Directory -Force $Outside, "$share\inner", 'C:\isores' | Out-Null
Set-Content "$Outside\secret.txt" 'outside-secret' -NoNewline
Set-Content "$Outside\hard.txt" 'hard' -NoNewline
Set-Content "$share\inner\ok.txt" 'ok' -NoNewline
New-Item -ItemType Junction -Path "$share\escape-j" -Target $Outside | Out-Null
New-Item -ItemType SymbolicLink -Path "$share\escape-s" -Target $Outside | Out-Null
New-Item -ItemType Junction -Path "$share\in-j" -Target "$share\inner" | Out-Null
New-Item -ItemType SymbolicLink -Path "$share\in-s" -Target 'inner' | Out-Null
New-Item -ItemType HardLink -Path "$share\hl.txt" -Target "$Outside\hard.txt" | Out-Null
Get-ChildItem $share -Force | Format-Table Name, LinkType, Target
