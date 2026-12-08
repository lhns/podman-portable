# OpenSearch (JVM, single node): cluster health, index one document and search it back; what the node says about vm.max_map_count.
# Gating: the checks that passed in all three Windows modes in two runs (docs/workloads-hard-apps.md).
$Gated = @('search-cluster-health', 'search-index-and-query', 'search-clean-stop')
$img = 'docker.io/opensearchproject/opensearch:2.19.8@sha256:0171f36eee4c50f5251e858458216612c4b86bbf4cba4eb28e3b0708944266cf'
$ctr = 'wl-search'
$base = 'http://127.0.0.1:18150'
function Log-Tail([string]$name) { ((& $podman logs --tail 3 $name 2>&1 | Out-String).Trim() -replace '\s*[\r\n]+\s*', ' / ') }
function Stop-Clean([string]$name, [string]$check, [int]$sec = 20) {
  $t = Get-Date
  & $podman stop -t $sec $name *> $null
  $rc = $LASTEXITCODE; $secs = [int]((Get-Date) - $t).TotalSeconds; $st = Ctr-State $name
  Result $check ($rc -eq 0 -and $secs -lt $sec) "stop exit $rc in $secs s (kill after $sec s); then $st"
}
if (Pull $img) {
  try {
    & $podman rm -f $ctr *> $null
    $o = & $podman run -d --name $ctr --ulimit nofile=65535:65535 -p 127.0.0.1:18150:9200 `
      -e discovery.type=single-node -e DISABLE_SECURITY_PLUGIN=true -e DISABLE_INSTALL_DEMO_CONFIG=true `
      -e 'OPENSEARCH_JAVA_OPTS=-Xms512m -Xmx512m' $img 2>&1 | Out-String
    $rc = $LASTEXITCODE
    $t = Get-Date; $box = @{ h = '' }
    $up = $rc -eq 0 -and (Wait-Until 240 {
        try { $box.h = Invoke-RestMethod -TimeoutSec 10 "$base/_cluster/health?wait_for_status=yellow&timeout=5s"; $box.h.status -in 'yellow', 'green' } catch { $box.h = "$_"; $false }
      })
    $secs = [int]((Get-Date) - $t).TotalSeconds
    $st = Ctr-State $ctr
    Result 'search-cluster-health' $up "$(if ($rc -eq 0) { "after $secs s: $(if ($box.h -is [string]) { $box.h } else { "status $($box.h.status), nodes $($box.h.number_of_nodes)" })" } else { "run failed rc ${rc}: $($o.Trim())" }); container $st [$(Log-Tail $ctr)]"

    # Info for the bootstrap question: the value inside the container and what the node logged about it
    $mm = (& $podman exec $ctr cat /proc/sys/vm/max_map_count 2>&1 | Out-String).Trim()
    $lg = (& $podman logs $ctr 2>&1 | Select-String -Pattern 'max_map_count|max virtual memory|bootstrap check|file descriptors' | Select-Object -First 4 | ForEach-Object { $_.Line.Trim() }) -join ' / '
    Result 'search-max-map-count' $true "/proc/sys/vm/max_map_count in the container: [$mm]; log lines: [$(if ($lg) { $lg } else { 'none' })]"

    if ($up) {
      $step = 'index'
      try {
        $doc = @{ title = 'wl hello'; n = 42 } | ConvertTo-Json
        $r = Invoke-RestMethod -TimeoutSec 60 -Method Put -ContentType 'application/json' -Body $doc "$base/wl/_doc/1?refresh=true"
        if ($r.result -notin 'created', 'updated') { throw "index result: $($r | ConvertTo-Json -Compress)" }
        $step = 'search'
        $q = @{ query = @{ match = @{ title = 'hello' } } } | ConvertTo-Json -Depth 5
        $s = Invoke-RestMethod -TimeoutSec 60 -Method Post -ContentType 'application/json' -Body $q "$base/wl/_search"
        $hit = $s.hits.hits | Select-Object -First 1
        Result 'search-index-and-query' ($s.hits.total.value -eq 1 -and $hit._source.n -eq 42) "hits $($s.hits.total.value), first: $($hit._source | ConvertTo-Json -Compress), took $($s.took) ms"
      } catch {
        Result 'search-index-and-query' $false "failed at step ${step}: $_; container $(Ctr-State $ctr) [$(Log-Tail $ctr)]"
      }
    }
    Stop-Clean $ctr 'search-clean-stop' 30
  } finally {
    & $podman rm -f $ctr *> $null
    Remove-Images @($img)
  }
}
