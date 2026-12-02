# As the runner's admin: finds a JDK and Maven, copies the project to $Work\tc and warms a Maven repo at $Work\m2 so the
# test can run offline as the standard user; writes the tool paths to $Tools\tc-env.json.
param([string]$Out, [string]$Tools, [string]$Work)
$ErrorActionPreference = 'Stop'
$jdk = $null
foreach ($v in 'JAVA_HOME_17_X64', 'JAVA_HOME_21_X64') { $p = [Environment]::GetEnvironmentVariable($v); if ($p -and (Test-Path "$p\bin\java.exe")) { $jdk = $p; break } }
if (-not $jdk -and $env:JAVA_HOME -and (Test-Path "$env:JAVA_HOME\bin\java.exe")) { $jdk = $env:JAVA_HOME }
if (-not $jdk) { throw 'no JDK 17 or 21 found' }
$mvn = (Get-Command mvn -ErrorAction SilentlyContinue).Source
if (-not $mvn) { $mvn = (Get-ChildItem 'C:\ProgramData\chocolatey\lib\maven' -Recurse -Filter 'mvn.cmd' -ErrorAction SilentlyContinue | Select-Object -First 1).FullName }
if (-not $mvn) { throw 'no mvn found' }
"jdk $jdk, mvn $mvn"
$env:JAVA_HOME = $jdk
Copy-Item "$PSScriptRoot\project" "$Work\tc" -Recurse -Force
New-Item -ItemType Directory -Force "$Work\m2" | Out-Null
Push-Location "$Work\tc"
try {
  & $mvn -B "-Dmaven.repo.local=$Work\m2" dependency:go-offline test-compile
  if ($LASTEXITCODE) { throw "mvn go-offline exit $LASTEXITCODE" }
  # the surefire plugin and its JUnit platform provider are only fetched when a test runs; WarmupTest needs no Docker
  & $mvn -B "-Dmaven.repo.local=$Work\m2" -Dtest=WarmupTest test
  if ($LASTEXITCODE) { throw "mvn warm-up test exit $LASTEXITCODE" }
} finally { Pop-Location }
@{ jdk = $jdk; mvn = $mvn } | ConvertTo-Json | Set-Content "$Tools\tc-env.json"
$global:LASTEXITCODE = 0
