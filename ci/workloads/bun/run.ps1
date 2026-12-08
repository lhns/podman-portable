# Bun: a server answering with a value computed in JS (JIT), a timed CPU loop, and a clean stop.
# Gating: the checks that passed in all three Windows modes in two runs (docs/workloads-hard-apps.md).
$Gated = @('bun-serve', 'bun-cpu-loop')
$img = 'docker.io/oven/bun:1.4.5@sha256:3aa040e5445efa09d75bb428a64ba50db13e2b3ac9b6b0c7f145615f62b2ee18'
$ctr = 'wl-bun'
function Log-Tail([string]$name) { ((& $podman logs --tail 3 $name 2>&1 | Out-String).Trim() -replace '\s*[\r\n]+\s*', ' / ') }
function Stop-Clean([string]$name, [string]$check, [int]$sec = 20) {
  $t = Get-Date
  & $podman stop -t $sec $name *> $null
  $rc = $LASTEXITCODE; $secs = [int]((Get-Date) - $t).TotalSeconds; $st = Ctr-State $name
  Result $check ($rc -eq 0 -and $secs -lt $sec) "stop exit $rc in $secs s (kill after $sec s); then $st"
}
if (Pull $img) {
  try {
    $o = Start-Sh $ctr $img "$WorkloadDir/app.sh" @('-e', 'MODE=serve', '-p', '127.0.0.1:18130:3000')
    $rc = $LASTEXITCODE
    $r = if ($rc -eq 0) { Get-Http 'http://127.0.0.1:18130/' 120 'BUN sum=' } else { $null }
    $st = Ctr-State $ctr
    $ok = $r -and $r.Ok -and $r.Body -match 'BUN sum=12390 version='
    Result 'bun-serve' $ok "$(if ($r) { "HTTP $($r.Code) after $($r.Secs) s: [$($r.Body)]" } else { "run failed rc ${rc}: $($o.Trim())" }); expected sum 12390; container $st [$(Log-Tail $ctr)]"
    # Who is PID 1 (bun itself, or an init the engine adds): round 1 stopped in 1 s on gVisor but not on stock Docker.
    Result 'bun-pid1' $true "/proc/1/comm [$((& $podman exec $ctr cat /proc/1/comm 2>&1 | Out-String).Trim())]"
    Stop-Clean $ctr 'bun-clean-stop'
    & $podman rm -f $ctr *> $null

    # CPU loop: the JIT result must be exact; the time is info for comparing engines
    $l = Run-ShTimed 180 $img "$WorkloadDir/app.sh" @('--name', $ctr, '-e', 'MODE=loop')
    $m = [regex]::Match($l.Out, 'LOOP sum=(\d+) ms=(\d+) version=(\S+)')
    Result 'bun-cpu-loop' ($l.Rc -eq 0 -and $m.Success -and $m.Groups[1].Value -eq '313950') "exit $($l.Rc) in $($l.Secs) s: $(if ($m.Success) { "sum $($m.Groups[1].Value) (expected 313950), loop $($m.Groups[2].Value) ms, version $($m.Groups[3].Value)" } else { "no result line: [$($l.Out.Substring([math]::Max(0, $l.Out.Length - 300)))]" })"
  } finally {
    & $podman rm -f $ctr *> $null
    Remove-Images @($img)
  }
}
