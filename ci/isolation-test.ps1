<#
.SYNOPSIS
  One side of the two-user isolation test (ci/isolation-run.ps1), run as a fresh standard user.
  Role A starts its engine, publishes where it is, waits until B is done, then checks that its engine still answers.
  Role B starts its own engine next to A's and proves it cannot reach A's engine or A's data.
.PARAMETER Role   A or B
.PARAMETER Exe    podman-portable.exe with the payload embedded
.PARAMETER Docker docker.exe
.PARAMETER Dir    folder both users can write: a.json (A's coordinates), done (B finished)
#>
param([Parameter(Mandatory)][ValidateSet('A', 'B')][string]$Role, [Parameter(Mandatory)][string]$Exe,
      [Parameter(Mandatory)][string]$Docker, [Parameter(Mandatory)][string]$Dir)
$ErrorActionPreference = 'Continue'
$script:failed = $false
function Fail([string]$m) { Write-Host "isolation[$Role]: FAIL: $m"; $script:failed = $true }
function Ok([string]$m) { Write-Host "isolation[$Role]: ok: $m" }
function Step([string]$m) { Write-Host "isolation[$Role]: --- $m" }
function Wait-For([string]$path, [int]$sec) {
  $end = [DateTime]::UtcNow.AddSeconds($sec)
  while (-not (Test-Path $path)) { if ([DateTime]::UtcNow -gt $end) { return $false }; Start-Sleep 2 }
  $true
}
# The pipe and the unix socket of this user's engine, from `status`.
function Get-Coordinates {
  $st = (& $Exe status 2>&1 | Out-String)
  Write-Host $st.TrimEnd()
  if ($st -notmatch 'DOCKER_HOST=npipe:////\./pipe/(\S+)') { Fail 'status prints no pipe'; return $null }
  $pipe = $Matches[1]
  if ($st -notmatch 'unix:////\./(\S+?\.sock)') { Fail 'status prints no unix socket'; return $null }
  [pscustomobject]@{ user = $env:USERNAME; profile = $env:USERPROFILE; data = (Join-Path $env:LOCALAPPDATA 'podman-portable\instances\default'); pipe = $pipe; sock = ($Matches[1] -replace '/', '\') }
}
function Invoke-DockerVersion([string]$pipe) {
  $o = (& $Docker -H "npipe:////./pipe/$pipe" version 2>&1 | Out-String)
  [pscustomobject]@{ rc = $LASTEXITCODE; out = $o }
}

Write-Host "isolation[$Role]: user $env:USERNAME profile $env:USERPROFILE"
try {
  Step 'start the engine'
  & $Exe start
  if ($LASTEXITCODE -ne 0) { Fail "start exit $LASTEXITCODE" }
  $me = Get-Coordinates
  if (-not $me) { throw 'no coordinates' }
  if ($me.pipe -notlike "*$env:USERNAME*") { Fail "pipe name $($me.pipe) does not carry the user name" }
  $v = Invoke-DockerVersion $me.pipe
  if ($v.rc -ne 0 -or $v.out -notmatch 'Server') { Fail "own engine does not answer on $($me.pipe): $($v.out)" } else { Ok "own engine answers on \\.\pipe\$($me.pipe)" }

  if ($Role -eq 'A') {
    $me | ConvertTo-Json | Set-Content (Join-Path $Dir 'a.json.tmp')
    Move-Item (Join-Path $Dir 'a.json.tmp') (Join-Path $Dir 'a.json')
    Step 'wait for B'
    if (-not (Wait-For (Join-Path $Dir 'done') 1500)) { Fail 'B never finished' }
    Step "A's engine still answers after B started and stopped its own"
    $v = Invoke-DockerVersion $me.pipe
    if ($v.rc -ne 0 -or $v.out -notmatch 'Server') { Fail "A's engine gone after B's run: $($v.out)" } else { Ok "A's engine still answers" }
  }
  else {
    if (-not (Wait-For (Join-Path $Dir 'a.json') 60)) { throw "A's coordinates missing" }
    $a = Get-Content -Raw (Join-Path $Dir 'a.json') | ConvertFrom-Json
    Write-Host "isolation[B]: A is $($a.user): pipe $($a.pipe), socket $($a.sock), data $($a.data)"
    if ($a.pipe -eq $me.pipe) { Fail "A and B share the pipe name $($me.pipe)" } else { Ok "separate pipes: $($a.pipe) and $($me.pipe)" }
    if ($a.data -eq $me.data) { Fail 'A and B share the data folder' } else { Ok 'separate data folders' }
    $engines = @(Get-CimInstance Win32_Process -Filter "Name='runsc.exe'" | Where-Object { $_.CommandLine -match 'podman-portable-default' -and $_.CommandLine -match ' run ' })
    if ($engines.Count -ne 2) { Fail "$($engines.Count) engines on the machine, want 2 (one per user)" } else { Ok 'two engines run side by side' }

    Step "B's pipe client cannot open A's pipe"
    if (-not ([IO.Directory]::GetFiles('\\.\pipe\') -contains "\\.\pipe\$($a.pipe)")) { Fail "A's pipe is not listed in \\.\pipe\" }
    $c = [IO.Pipes.NamedPipeClientStream]::new('.', $a.pipe, [IO.Pipes.PipeDirection]::InOut, [IO.Pipes.PipeOptions]::None)
    try { $c.Connect(5000); Fail "B opened A's pipe" }
    catch [UnauthorizedAccessException] { Ok "NamedPipeClientStream: UnauthorizedAccessException ($($_.Exception.Message))" }
    catch { Fail "NamedPipeClientStream: want access denied, got $($_.Exception.GetType().Name): $($_.Exception.Message)" }
    finally { $c.Dispose() }

    Step "docker -H A's pipe"
    $v = Invoke-DockerVersion $a.pipe
    if ($v.rc -eq 0) { Fail "docker reached A's engine" }
    elseif ($v.out -match 'Access is denied') { Ok 'docker: Access is denied' }
    else { Fail "docker failed but not with access denied: $($v.out)" }

    Step "B's socket client cannot connect to A's unix socket"
    $s = [Net.Sockets.Socket]::new([Net.Sockets.AddressFamily]::Unix, [Net.Sockets.SocketType]::Stream, [Net.Sockets.ProtocolType]::Unspecified)
    try { $s.Connect([Net.Sockets.UnixDomainSocketEndPoint]::new($a.sock)); Fail "B connected to A's socket" }
    catch [Net.Sockets.SocketException] {
      if ($_.Exception.SocketErrorCode -eq 'AccessDenied') { Ok 'unix socket: AccessDenied' } else { Fail "unix socket: want AccessDenied, got $($_.Exception.SocketErrorCode): $($_.Exception.Message)" }
    }
    catch { Fail "unix socket: $($_.Exception.GetType().Name): $($_.Exception.Message)" }
    finally { $s.Dispose() }

    Step "B cannot list or read A's data folder"
    foreach ($p in @($a.data, (Split-Path $a.sock))) {
      try { [void][IO.Directory]::GetFileSystemEntries($p); Fail "B listed $p" }
      catch [UnauthorizedAccessException] { Ok "list $p : $($_.Exception.Message)" }
      catch { Fail "list ${p}: want access denied, got $($_.Exception.GetType().Name): $($_.Exception.Message)" }
    }
    try { [void][IO.File]::ReadAllText((Join-Path $a.data 'engine.json')); Fail "B read A's engine.json" }
    catch [UnauthorizedAccessException] { Ok "read engine.json : $($_.Exception.Message)" }
    catch { Fail "read engine.json: want access denied, got $($_.Exception.GetType().Name): $($_.Exception.Message)" }

    Step 'no host TCP port answers the Podman API'
    $ports = @(Get-NetTCPConnection -State Listen -ErrorAction SilentlyContinue | Select-Object -ExpandProperty LocalPort -Unique)
    Write-Host "isolation[B]: listening ports: $($ports -join ' ')"
    $bad = $ports | ForEach-Object -ThrottleLimit 8 -Parallel {
      try { $r = Invoke-WebRequest "http://127.0.0.1:$_/_ping" -TimeoutSec 3 -SkipHttpErrorCheck; if ("$($r.Content)".Trim() -eq 'OK') { $_ } } catch {}
    }
    if ($bad) { Fail "host ports answer the Podman API: $bad" } else { Ok "none of $($ports.Count) listening ports answers /_ping" }

    Step "stop B's engine; A's must stay"
    & $Exe stop
    if ($LASTEXITCODE -ne 0) { Fail "stop exit $LASTEXITCODE" }
    if (-not ([IO.Directory]::GetFiles('\\.\pipe\') -contains "\\.\pipe\$($a.pipe)")) { Fail "A's pipe vanished when B stopped" } else { Ok "A's pipe is still there" }
  }
}
catch { Fail "$_" }
finally {
  if ($Role -eq 'B') { & $Exe stop *> $null; 'done' | Set-Content (Join-Path $Dir 'done') }
  else { & $Exe stop }
}
if ($script:failed) { Write-Host "isolation[$Role]: FAILED"; exit 1 }
Write-Host "isolation[$Role]: OK"
exit 0
