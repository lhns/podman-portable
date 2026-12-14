# RabbitMQ (Erlang, BEAM JIT): broker up, then declare a queue, publish and get one message through the management API.
# Gating: broker, round trip and stop passed in all three Windows modes and on Linux in two runs (49360965571, 49373810013).
$Gated = @('rabbitmq-ping', 'rabbitmq-roundtrip', 'rabbitmq-clean-stop')
$img = 'docker.io/library/rabbitmq:3.13.7-management@sha256:e582c0bc7766f3342496d8485efb5a1df782b5ce3886ad017e2eaae442311f69'
$ctr = 'wl-rabbitmq'
function Log-Tail([string]$name) { ((& $podman logs --tail 3 $name 2>&1 | Out-String).Trim() -replace '\s*[\r\n]+\s*', ' / ') }
function Stop-Clean([string]$name, [string]$check, [int]$sec = 20) {
  $t = Get-Date
  & $podman stop -t $sec $name *> $null
  $rc = $LASTEXITCODE; $secs = [int]((Get-Date) - $t).TotalSeconds; $st = Ctr-State $name
  Result $check ($rc -eq 0 -and $secs -lt $sec) "stop exit $rc in $secs s (kill after $sec s); then $st"
}
$auth = @{ Authorization = 'Basic ' + [Convert]::ToBase64String([Text.Encoding]::ASCII.GetBytes('wl:wlpass')); 'Content-Type' = 'application/json' }
function Api([string]$method, [string]$path, [string]$body = '') {
  $a = @{ UseBasicParsing = $true; TimeoutSec = 30; SkipHttpErrorCheck = $true; Method = $method; Headers = $auth; Uri = "http://127.0.0.1:18120/api/$path" }
  if ($body) { $a.Body = $body }
  Invoke-WebRequest @a
}
# Start-Rabbit <env args>: the broker, ready when the management API answers from the host. No exec before that: a root CLI
# call before the server wrote its .erlang.cookie creates it root-owned and the server then fails with eacces (round 1).
function Start-Rabbit([string[]]$envArgs) {
  & $podman rm -f $ctr *> $null
  $o = & $podman run -d --name $ctr -e RABBITMQ_DEFAULT_USER=wl -e RABBITMQ_DEFAULT_PASS=wlpass @envArgs -p 127.0.0.1:18120:15672 $img 2>&1 | Out-String
  $rc = $LASTEXITCODE
  $t = Get-Date; $box = @{ up = $false }
  if ($rc -eq 0) {
    Wait-Until 180 {
      try { $box.up = (Api 'Get' 'overview').StatusCode -eq 200 } catch {}
      $box.up -or (& $podman inspect --format '{{.State.Running}}' $ctr 2>&1 | Out-String).Trim() -ne 'true'  # gone: stop waiting
    } | Out-Null
  }
  $up = $box.up
  [pscustomobject]@{ Up = [bool]$up; Rc = $rc; Out = $o.Trim(); Secs = [int]((Get-Date) - $t).TotalSeconds; St = (Ctr-State $ctr) }
}
if (Pull $img) {
  try {
    $s = Start-Rabbit @()
    $ping = if ($s.Up) { (& $podman exec --user rabbitmq $ctr rabbitmq-diagnostics -q ping 2>&1 | Out-String).Trim() } else { '' }
    $up = $s.Up -and $LASTEXITCODE -eq 0
    Result 'rabbitmq-ping' $up "$(if ($s.Rc -eq 0) { "API $(if ($s.Up) { 'up' } else { 'not up' }) after $($s.Secs) s, ping [$ping]" } else { "run failed rc $($s.Rc): $($s.Out)" }); container $($s.St) [$(Log-Tail $ctr)]"
    if (-not $s.Up) {
      # Diagnosis: the BEAM JIT with single-mapped code memory (default: the same pages mapped twice, RW and RX).
      Copy-Item "$Out/ctr-$ctr.log" "$Out/ctr-$ctr-default.log" -ErrorAction SilentlyContinue
      $s2 = Start-Rabbit @('-e', 'RABBITMQ_SERVER_ADDITIONAL_ERL_ARGS=+JMsingle true')
      Result 'rabbitmq-jit-single-map' $s2.Up "+JMsingle true: API $(if ($s2.Up) { 'up' } else { 'not up' }) after $($s2.Secs) s; container $($s2.St) [$(Log-Tail $ctr)]"
      $up = $s2.Up
    }
    if ($up) {
      $step = 'wait-api'; $got = ''
      try {
        # The management plugin can start after the broker answers ping.
        if (-not (Wait-Until 90 { try { (Api 'Get' 'overview').StatusCode -eq 200 } catch { $false } })) { throw 'management API did not answer 200 within 90 s' }
        $step = 'declare-queue'
        $r = Api 'Put' 'queues/%2F/wl' (@{ durable = $false } | ConvertTo-Json)
        if ($r.StatusCode -notin 201, 204) { throw "HTTP $($r.StatusCode) $($r.Content)" }
        $step = 'publish'
        $r = Api 'Post' 'exchanges/%2F/amq.default/publish' (@{ properties = @{}; routing_key = 'wl'; payload = 'hello-from-wl'; payload_encoding = 'string' } | ConvertTo-Json)
        if ($r.StatusCode -ne 200 -or $r.Content -notmatch '"routed" ?: ?true') { throw "HTTP $($r.StatusCode) $($r.Content)" }
        $step = 'get'
        $r = Api 'Post' 'queues/%2F/wl/get' (@{ count = 1; ackmode = 'ack_requeue_false'; encoding = 'auto' } | ConvertTo-Json)
        $got = "$($r.Content)"
        if ($r.StatusCode -ne 200) { throw "HTTP $($r.StatusCode) $got" }
        Result 'rabbitmq-roundtrip' ($got -match 'hello-from-wl') "queue declared, published, got: [$got]"
      } catch {
        Result 'rabbitmq-roundtrip' $false "failed at step ${step}: $_; got [$got]; container $(Ctr-State $ctr) [$(Log-Tail $ctr)]"
      }
    }
    Stop-Clean $ctr 'rabbitmq-clean-stop' 30
  } finally {
    & $podman rm -f $ctr *> $null
    Remove-Images @($img)
  }
}
