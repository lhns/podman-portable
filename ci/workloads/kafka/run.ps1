# Kafka (JVM, KRaft single node): wait for the broker, create a topic, produce one message and consume it back.
# Gating: the checks that passed in all three Windows modes in two runs (docs/workloads-hard-apps.md).
$Gated = @('kafka-broker-up', 'kafka-roundtrip', 'kafka-clean-stop')
$img = 'docker.io/apache/kafka:3.9.2@sha256:05b4616e0702ef2729327705d54ad6b50ea70b271c4b730fabd2320789fb7b02'
$ctr = 'wl-kafka'
function Log-Tail([string]$name) { ((& $podman logs --tail 3 $name 2>&1 | Out-String).Trim() -replace '\s*[\r\n]+\s*', ' / ') }
function Stop-Clean([string]$name, [string]$check, [int]$sec = 20) {
  $t = Get-Date
  & $podman stop -t $sec $name *> $null
  $rc = $LASTEXITCODE; $secs = [int]((Get-Date) - $t).TotalSeconds; $st = Ctr-State $name
  Result $check ($rc -eq 0 -and $secs -lt $sec) "stop exit $rc in $secs s (kill after $sec s); then $st"
}
# Exec-Sh <ctr> <file> <seconds>: runs an sh file from the workload folder in a running container (base64, no bind mount).
function Exec-Sh([string]$ctr, [string]$file, [int]$sec) {
  $b64 = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes(((Get-Content -Raw $file) -replace "`r", '')))
  Invoke-Timed $sec @('exec', $ctr, 'sh', '-c', "echo $b64 | base64 -d >/tmp/wl.sh && sh /tmp/wl.sh")
}
if (Pull $img) {
  try {
    & $podman rm -f $ctr *> $null
    $o = & $podman run -d --name $ctr -e KAFKA_HEAP_OPTS=-Xmx512m $img 2>&1 | Out-String
    $rc = $LASTEXITCODE
    $t = Get-Date; $box = @{ out = '' }
    $up = $rc -eq 0 -and (Wait-Until 180 { $box.out = (& $podman exec $ctr /opt/kafka/bin/kafka-topics.sh --bootstrap-server localhost:9092 --list 2>&1 | Out-String).Trim(); $LASTEXITCODE -eq 0 })
    $secs = [int]((Get-Date) - $t).TotalSeconds
    $st = Ctr-State $ctr
    Result 'kafka-broker-up' $up "$(if ($rc -eq 0) { "kafka-topics --list $(if ($up) { 'ok' } else { 'failed' }) after $secs s: [$($box.out)]" } else { "run failed rc ${rc}: $($o.Trim())" }); container $st [$(Log-Tail $ctr)]"
    if ($up) {
      $x = Exec-Sh $ctr "$WorkloadDir/produce-consume.sh" 240
      $ok = $x.Rc -eq 0 -and $x.Out -match 'PRODUCE rc=0' -and $x.Out -match 'CONSUME rc=0 msg=hello-from-wl'
      Result 'kafka-roundtrip' $ok "exec exit $($x.Rc) in $($x.Secs) s: [$($x.Out -replace '\s*[\r\n]+\s*', ' / ')]; container $(Ctr-State $ctr)"
    }
    Stop-Clean $ctr 'kafka-clean-stop' 30
  } finally {
    & $podman rm -f $ctr *> $null
    Remove-Images @($img)
  }
}
