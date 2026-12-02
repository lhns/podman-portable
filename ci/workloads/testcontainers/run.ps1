# Testcontainers (Java) against the engine's Docker API on the named pipe: a PostgreSQL container, SELECT 1 over JDBC; first
# with Ryuk disabled, then with Ryuk (which bind-mounts the docker socket; inside the sandbox the API is on TCP 8888).
$ci = [Globalization.CultureInfo]::InvariantCulture
$tcEnv = Get-Content -Raw "$Tools\tc-env.json" | ConvertFrom-Json
$pgImg = 'docker.io/library/postgres:16-alpine'; $ryukImg = 'docker.io/testcontainers/ryuk:0.11.0'
if ((Pull $pgImg) -and (Pull $ryukImg)) {
  $env:JAVA_HOME = $tcEnv.jdk
  $env:PATH = "$($tcEnv.jdk)\bin;$(Split-Path $tcEnv.mvn);$env:PATH"
  $env:DOCKER_HOST = "npipe:////./pipe/$Pipe"
  $env:TESTCONTAINERS_CHECKS_DISABLE = 'true'
  $mvn = $tcEnv.mvn
  function Run-Mvn([string]$tag, [bool]$offline = $true) {
    $log = "$Out\mvn-$tag.log"
    $a = @('-B', "-Dmaven.repo.local=$Work\m2", 'test')
    if ($offline) { $a = @('-B', '-o', "-Dmaven.repo.local=$Work\m2", 'test') }
    $sw = [Diagnostics.Stopwatch]::StartNew()
    Push-Location "$Work\tc"
    try {
      $j = Start-Job { param($m, $a, $dir, $e) $env:DOCKER_HOST = $e.h; $env:JAVA_HOME = $e.j; $env:PATH = $e.p; $env:TESTCONTAINERS_RYUK_DISABLED = $e.r
        if ($e.o) { $env:TESTCONTAINERS_DOCKER_SOCKET_OVERRIDE = $e.o }
        Set-Location $dir; & $m @a 2>&1 | Out-String } -ArgumentList $mvn, $a, "$Work\tc", @{ h = $env:DOCKER_HOST; j = $env:JAVA_HOME; p = $env:PATH; r = $env:TESTCONTAINERS_RYUK_DISABLED; o = $env:TESTCONTAINERS_DOCKER_SOCKET_OVERRIDE }
      $done = Wait-Job $j -Timeout 900
      $o = if ($done) { Receive-Job $j } else { Stop-Job $j; 'TIMEOUT after 900 s' }
      Remove-Job $j -Force
    } finally { Pop-Location }
    $o | Set-Content $log
    $rc = if ($o -match 'BUILD SUCCESS') { 0 } else { 1 }
    # keep the surefire reports of this run
    if (Test-Path "$Work\tc\target\surefire-reports") { Copy-Item "$Work\tc\target\surefire-reports" "$Out\surefire-$tag" -Recurse -Force }
    Remove-Item "$Work\tc\target\surefire-reports" -Recurse -Force -ErrorAction SilentlyContinue
    $err = ($o -split "`n" | Where-Object { $_ -match 'ERROR|Exception|Could not|Caused by|FAIL|Tests run:' } | ForEach-Object { $_.Trim() } | Select-Object -First 8) -join ' / '
    [pscustomobject]@{ Rc = $rc; Secs = [int]$sw.Elapsed.TotalSeconds; Out = $o; Err = $err }
  }
  function Leftovers { (& $podman ps -a --format '{{.Names}} {{.Image}}' 2>&1 | Out-String).Trim() -replace '\s*[\r\n]+\s*', '; ' }
  try {
    # --- Ryuk disabled
    $env:TESTCONTAINERS_RYUK_DISABLED = 'true'
    $r = Run-Mvn 'ryuk-disabled'
    if ($r.Rc -ne 0 -and $r.Out -match 'artifact .* not found|offline mode|Cannot access .* in offline mode|Could not resolve') {
      Skip 'tc-offline-miss' "offline run missed an artifact ($($r.Err)); retrying online"
      $r = Run-Mvn 'ryuk-disabled-online' $false
    }
    Check 'tc-postgres-select1-ryuk-disabled' ($r.Rc -eq 0) "mvn test $(if ($r.Rc -eq 0) { 'BUILD SUCCESS' } else { 'failed' }) in $($r.Secs) s; $($r.Err)"
    $left = Leftovers
    if ($r.Rc -ne 0) {
      # Diagnosis: Testcontainers waits for a log line; are the logs of a default-driver container empty?
      Pull 'docker.io/library/alpine:3.20' | Out-Null
      $d = (& $podman run -d --name wl-logdiag docker.io/library/alpine:3.20 echo hello-log 2>&1 | Out-String).Trim()
      Start-Sleep 3
      $lg = (& $podman logs wl-logdiag 2>&1 | Out-String).Trim()
      $drv = (& $podman inspect --format '{{.HostConfig.LogConfig.Type}}' wl-logdiag 2>&1 | Out-String).Trim()
      & $podman rm -f wl-logdiag *> $null
      Skip 'tc-log-diagnosis' "default log driver [$drv], podman logs of 'echo hello-log' -> [$lg]"
      $env:WL_JSON_LOG = '1'
      $rj = Run-Mvn 'ryuk-disabled-jsonlog'
      Remove-Item Env:\WL_JSON_LOG -ErrorAction SilentlyContinue
      Check 'tc-postgres-select1-json-log-driver' ($rj.Rc -eq 0) "same test with the json-file log driver requested: $(if ($rj.Rc -eq 0) { 'BUILD SUCCESS' } else { 'failed' }) in $($rj.Secs) s; $($rj.Err)"
    }
    & $podman ps -aq | ForEach-Object { & $podman rm -f $_ *> $null }

    # --- Ryuk enabled
    $env:TESTCONTAINERS_RYUK_DISABLED = 'false'
    $r = Run-Mvn 'ryuk'
    Check 'tc-with-ryuk' ($r.Rc -eq 0) "mvn test $(if ($r.Rc -eq 0) { 'BUILD SUCCESS' } else { 'failed' }) in $($r.Secs) s; $($r.Err)"
    if ($r.Rc -ne 0) {
      $ryukLines = ($r.Out -split "`n" | Where-Object { $_ -match 'ryuk|socket|docker\.sock|mount|bind' } | ForEach-Object { $_.Trim() } | Select-Object -First 6) -join ' / '
      Skip 'tc-ryuk-error-lines' $ryukLines
      # Where is a docker socket in the engine? Try the paths the engine might have, as the override.
      $found = (& $podman info --format '{{.Host.RemoteSocket.Path}} exists={{.Host.RemoteSocket.Exists}}' 2>&1 | Out-String).Trim()
      $probe = (& $podman run --rm $pgImg sh -c 'ls -l /var/run/docker.sock /run/podman/podman.sock /run/docker.sock 2>&1' 2>&1 | Out-String).Trim()
      Skip 'tc-docker-socket-in-engine' "podman info: [$found]; inside a container: [$probe]"
      $env:TESTCONTAINERS_DOCKER_SOCKET_OVERRIDE = '/run/podman/podman.sock'
      $r2 = Run-Mvn 'ryuk-socket-override'
      Skip 'tc-ryuk-with-socket-override' "TESTCONTAINERS_DOCKER_SOCKET_OVERRIDE=/run/podman/podman.sock: $(if ($r2.Rc -eq 0) { 'BUILD SUCCESS' } else { 'failed' }) in $($r2.Secs) s; $($r2.Err)"
      Remove-Item Env:\TESTCONTAINERS_DOCKER_SOCKET_OVERRIDE -ErrorAction SilentlyContinue
    }
    Skip 'tc-containers-after-run' "left after the ryuk-disabled run: [$left]; after the ryuk run: [$(Leftovers)]"
  } finally { & $podman ps -aq | ForEach-Object { & $podman rm -f $_ *> $null } }
}
