# MongoDB: 8.0 first (needs a CPU with AVX); only when it does not come up, 4.4 (the last release without AVX) with the legacy shell.
# Gating: the checks that passed in all three Windows modes in two runs (docs/workloads-hard-apps.md).
$Gated = @('mongodb-8-roundtrip', 'mongodb-8-clean-stop')
$img8 = 'docker.io/library/mongo:8.0.38@sha256:9441accde1ef1963cd2c03f8b375d0e68fd0eec1ee087fb5735a4a688023e4f4'
$img44 = 'docker.io/library/mongo:4.4.29@sha256:52c42cbab240b3c5b1748582cc13ef46d521ddacae002bbbda645cebed270ec0'
function Log-Tail([string]$name) { ((& $podman logs --tail 3 $name 2>&1 | Out-String).Trim() -replace '\s*[\r\n]+\s*', ' / ') }
# Test-Mongo <label> <image> <shell binary> <why>: start, wait for a ping, insert + find through the shell (exec, no quotes in the
# arguments), clean stop. Sets $script:mongoOk (Result writes to the output, so no return value).
function Test-Mongo([string]$label, [string]$img, [string]$shell, [string]$why) {
  $ctr = "wl-mongodb-$label"
  $name = "mongodb-$label"
  try {
    & $podman rm -f $ctr *> $null
    $o = & $podman run -d --name $ctr $img 2>&1 | Out-String
    $rc = $LASTEXITCODE
    $t = Get-Date; $box = @{ out = '' }
    # Done when the ping answers 1, or when the container has already died (no point in waiting then).
    if ($rc -eq 0) {
      Wait-Until 120 {
        $box.out = (& $podman exec $ctr $shell --quiet --eval 'db.runCommand({ping:1}).ok' 2>&1 | Out-String).Trim()
        if ($box.out -eq '1') { $true } else { (& $podman inspect --format '{{.State.Running}}' $ctr 2>&1 | Out-String).Trim() -ne 'true' }
      } | Out-Null
    }
    $secs = [int]((Get-Date) - $t).TotalSeconds
    $up = $rc -eq 0 -and $box.out -eq '1'
    $script:avx = ((& $podman logs $ctr 2>&1 | Select-String -Pattern 'AVX' | Select-Object -First 3 | ForEach-Object { $_.Line.Trim() }) -join ' / ')
    $st = Ctr-State $ctr
    if (-not $up) {
      Result "$name-roundtrip" $false "$why; not up after $secs s: $(if ($rc -eq 0) { "last ping output [$($box.out)]" } else { "run failed rc ${rc}: $($o.Trim())" }); container $st [$(Log-Tail $ctr)]"
      Result "$name-avx-in-log" ([bool]$script:avx) "log lines mentioning AVX: [$(if ($script:avx) { $script:avx } else { 'none' })]"
      $script:mongoOk = $false; return
    }
    $ins = (& $podman exec $ctr $shell --quiet --eval 'db.wl.insertOne({k:7,v:42}).acknowledged' 2>&1 | Out-String).Trim()
    $irc = $LASTEXITCODE
    $find = (& $podman exec $ctr $shell --quiet --eval 'db.wl.findOne({k:7}).v' 2>&1 | Out-String).Trim()
    $frc = $LASTEXITCODE
    $ok = $irc -eq 0 -and $frc -eq 0 -and $ins -eq 'true' -and $find -eq '42'
    Result "$name-roundtrip" $ok "$why; up after $secs s; insertOne acknowledged [$ins] (exit $irc), findOne v [$find] (exit $frc, expected 42); container $(Ctr-State $ctr) [$(Log-Tail $ctr)]"
    $t = Get-Date
    & $podman stop -t 30 $ctr *> $null
    $src = $LASTEXITCODE; $ssecs = [int]((Get-Date) - $t).TotalSeconds
    Result "$name-clean-stop" ($src -eq 0 -and $ssecs -lt 30) "stop exit $src in $ssecs s (kill after 30 s); then $(Ctr-State $ctr)"
    $script:mongoOk = $ok
  } finally { & $podman rm -f $ctr *> $null }
}

if (Pull $img8) {
  $script:mongoOk = $false
  Test-Mongo '8' $img8 'mongosh' 'mongo 8.0 (needs AVX)'
  Remove-Images @($img8)
  if (-not $script:mongoOk -and (Pull $img44)) {
    Test-Mongo '44' $img44 'mongo' 'mongo 4.4.29, tried because 8.0 did not work (4.4 needs no AVX)'
    Remove-Images @($img44)
  }
}
