# OpenResty (nginx + LuaJIT): a Lua handler with a hot loop (traced and compiled by LuaJIT) answering on a published port.
# The exemplar of the hard apps (docs/workloads-hard-apps.md): every check is info (Result) until it is listed in $Gated.
# Gating: the checks that passed in all three Windows modes in two runs (docs/workloads-hard-apps.md).
$Gated = @('openresty-lua-handler', 'openresty-clean-stop')
$img = 'docker.io/openresty/openresty:1.31.9.1-2-alpine@sha256:604c8c67ac5531f564c4ad282a8c3bb137c5a5ecb6caefb6e4354fae9d96b637'
$ctr = 'wl-openresty'
if (Pull $img) {
  try {
    $o = Start-Sh $ctr $img "$WorkloadDir/start.sh" @('-p', '127.0.0.1:18090:80')
    $started = $LASTEXITCODE -eq 0
    $s = 12390  # the handler's sum: (7 * 20000000 * 20000001 / 2) mod 1000003
    $r = if ($started) { Get-Http 'http://127.0.0.1:18090/lua' 120 'LUA sum=' } else { $null }
    $ok = $r -and $r.Ok -and $r.Body -match "LUA sum=$s jit=true"
    $state = Ctr-State $ctr
    Result 'openresty-lua-handler' $ok "$(if ($r) { "HTTP $($r.Code) after $($r.Secs) s: [$($r.Body)]" } else { "run failed: $($o.Trim())" }); expected sum $s; container $state"
    $t = Get-Date
    & $podman stop -t 10 $ctr *> $null
    $rc = $LASTEXITCODE; $secs = [int]((Get-Date) - $t).TotalSeconds; $st = Ctr-State $ctr
    # Clean: nginx ends on SIGTERM, well before the 10 s kill.
    Result 'openresty-clean-stop' ($rc -eq 0 -and $secs -lt 10 -and $st -match 'exit=0') "stop exit $rc in $secs s; then $st"
  } finally {
    & $podman rm -f $ctr *> $null
    Remove-Images @($img)
  }
}
