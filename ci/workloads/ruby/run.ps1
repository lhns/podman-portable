# Ruby (YJIT, a JIT): Sinatra installed with gem install at start, answering a computed value and whether YJIT is on.
# Gating: the checks that passed in all three Windows modes in two runs (docs/workloads-hard-apps.md).
$Gated = @('ruby-sinatra', 'ruby-yjit-on', 'ruby-clean-stop')
$img = 'docker.io/library/ruby:3.3.14-alpine@sha256:218e5df19efda62fdee39a6f9b016d277a5f0c6e3e89345047ac83c88b97b203'
$ctr = 'wl-ruby'
function Log-Tail([string]$name) { ((& $podman logs --tail 3 $name 2>&1 | Out-String).Trim() -replace '\s*[\r\n]+\s*', ' / ') }
function Stop-Clean([string]$name, [string]$check, [int]$sec = 20) {
  $t = Get-Date
  & $podman stop -t $sec $name *> $null
  $rc = $LASTEXITCODE; $secs = [int]((Get-Date) - $t).TotalSeconds; $st = Ctr-State $name
  Result $check ($rc -eq 0 -and $secs -lt $sec) "stop exit $rc in $secs s (kill after $sec s); then $st"
}
if (Pull $img) {
  try {
    # APP_ENV=production: Sinatra's development mode only admits localhost-like Host headers
    $o = Start-Sh $ctr $img "$WorkloadDir/app.sh" @('-e', 'RUBY_YJIT_ENABLE=1', '-e', 'APP_ENV=production', '-p', '127.0.0.1:18195:4567')
    $rc = $LASTEXITCODE
    $r = if ($rc -eq 0) { Get-Http 'http://127.0.0.1:18195/' 240 'RUBY sum=' } else { $null }
    $st = Ctr-State $ctr
    Result 'ruby-sinatra' ($r -and $r.Ok -and $r.Body -match 'RUBY sum=252 ') "$(if ($r) { "HTTP $($r.Code) after $($r.Secs) s: [$($r.Body)]" } else { "run failed rc ${rc}: $($o.Trim())" }); expected sum 252; container $st [$(Log-Tail $ctr)]"
    Result 'ruby-yjit-on' ($r -and $r.Body -match 'yjit=true') "page said: [$(if ($r) { $r.Body } else { 'no page' })]"
    Stop-Clean $ctr 'ruby-clean-stop'
  } finally {
    & $podman rm -f $ctr *> $null
    Remove-Images @($img)
  }
}
