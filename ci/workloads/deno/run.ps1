# Deno: a server answering with a value computed in JS (JIT), a timed CPU loop, and a clean stop.
# Gating: the checks that passed in all three Windows modes in two runs (docs/workloads-hard-apps.md).
$Gated = @('deno-serve', 'deno-cpu-loop', 'deno-clean-stop')
$img = 'docker.io/denoland/deno:2.9.8@sha256:a0d88a7fcbd44f062cba2748e19df67d30290ad12aa203c7c1e0b12462c483f0'
$ctr = 'wl-deno'
function Log-Tail([string]$name) { ((& $podman logs --tail 3 $name 2>&1 | Out-String).Trim() -replace '\s*[\r\n]+\s*', ' / ') }
function Stop-Clean([string]$name, [string]$check, [int]$sec = 20) {
  $t = Get-Date
  & $podman stop -t $sec $name *> $null
  $rc = $LASTEXITCODE; $secs = [int]((Get-Date) - $t).TotalSeconds; $st = Ctr-State $name
  Result $check ($rc -eq 0 -and $secs -lt $sec) "stop exit $rc in $secs s (kill after $sec s); then $st"
}
if (Pull $img) {
  try {
    $o = Start-Sh $ctr $img "$WorkloadDir/app.sh" @('-e', 'MODE=serve', '-p', '127.0.0.1:18140:3000')
    $rc = $LASTEXITCODE
    $r = if ($rc -eq 0) { Get-Http 'http://127.0.0.1:18140/' 120 'DENO sum=' } else { $null }
    $st = Ctr-State $ctr
    $ok = $r -and $r.Ok -and $r.Body -match 'DENO sum=12390 version='
    Result 'deno-serve' $ok "$(if ($r) { "HTTP $($r.Code) after $($r.Secs) s: [$($r.Body)]" } else { "run failed rc ${rc}: $($o.Trim())" }); expected sum 12390; container $st [$(Log-Tail $ctr)]"
    Stop-Clean $ctr 'deno-clean-stop'
    & $podman rm -f $ctr *> $null

    # CPU loop: the JIT result must be exact; the time is info for comparing engines
    $l = Run-ShTimed 180 $img "$WorkloadDir/app.sh" @('--name', $ctr, '-e', 'MODE=loop')
    $m = [regex]::Match($l.Out, 'LOOP sum=(\d+) ms=(\d+) version=(\S+)')
    Result 'deno-cpu-loop' ($l.Rc -eq 0 -and $m.Success -and $m.Groups[1].Value -eq '313950') "exit $($l.Rc) in $($l.Secs) s: $(if ($m.Success) { "sum $($m.Groups[1].Value) (expected 313950), loop $($m.Groups[2].Value) ms, version $($m.Groups[3].Value)" } else { "no result line: [$($l.Out.Substring([math]::Max(0, $l.Out.Length - 300)))]" })"
  } finally {
    & $podman rm -f $ctr *> $null
    Remove-Images @($img)
  }
}
