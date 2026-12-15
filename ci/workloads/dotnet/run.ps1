# .NET (CoreCLR tiered JIT) with the ASP.NET sample app: GET /, dotnet --info, clean stop.
# Gating: the checks that passed in all three Windows modes in two runs (docs/workloads-hard-apps.md); the app
# and its stop since the JIT's double mapping and the PE metadata are fixed (gvisor-windows ADR 0059).
$Gated = @('dotnet-info', 'dotnet-aspnet-home', 'dotnet-clean-stop')
$img = 'mcr.microsoft.com/dotnet/samples:aspnetapp@sha256:2b829a1c64032e17d0fd4ba55d18d0553b7a1e0d0b740f1aa2df8d3021008db6'
$ctr = 'wl-dotnet'; $info = 'wl-dotnet-info'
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
    $o = & $podman run -d --name $ctr -p 127.0.0.1:18110:8080 $img 2>&1 | Out-String
    $rc = $LASTEXITCODE
    $r = if ($rc -eq 0) { Get-Http 'http://127.0.0.1:18110/' 120 'aspnetapp|\.NET' } else { $null }
    $st = Ctr-State $ctr
    Result 'dotnet-aspnet-home' ($r -and $r.Ok) "$(if ($r) { "HTTP $($r.Code) after $($r.Secs) s, body $($r.Body.Length) bytes" } else { "run failed rc ${rc}: $($o.Trim())" }); container $st [$(Log-Tail $ctr)]"
    Stop-Clean $ctr 'dotnet-clean-stop'
    if (-not ($r -and $r.Ok)) {
      # Diagnosis: the same app with W^X off (default on: JIT code pages double-mapped from a shared memory object, RW and RX).
      foreach ($v in @(@('wx-off', 'DOTNET_EnableWriteXorExecute=0'), @('wx-off-no-tiering', 'DOTNET_EnableWriteXorExecute=0', 'DOTNET_TieredCompilation=0'))) {
        & $podman rm -f $ctr *> $null
        $envs = @($v[1..($v.Count - 1)] | ForEach-Object { '-e', $_ })
        $o = & $podman run -d --name $ctr @envs -p 127.0.0.1:18110:8080 $img 2>&1 | Out-String
        $r2 = Get-Http 'http://127.0.0.1:18110/' 90 'aspnetapp|\.NET'
        Result "dotnet-aspnet-$($v[0])" $r2.Ok "$($v[1..($v.Count - 1)] -join ' '): HTTP $($r2.Code) after $($r2.Secs) s; container $(Ctr-State $ctr) [$(Log-Tail $ctr)]"
      }
      & $podman rm -f $ctr *> $null
    }

    # dotnet --info: the runtime the app ran on (no SDK in this image, so only the host and runtimes are listed)
    & $podman rm -f $info *> $null
    $i = Invoke-Timed 120 @('run', '--rm', '--name', $info, '--entrypoint', 'dotnet', $img, '--info')
    $lines = ($i.Out -split '\r?\n' | Where-Object { $_ -match 'Version:|Architecture:|RID:|Microsoft\.\w+\.App \d' } | ForEach-Object { $_.Trim() } | Select-Object -First 8) -join ' / '
    Result 'dotnet-info' ($i.Rc -eq 0 -and $lines -ne '') "exit $($i.Rc) in $($i.Secs) s: [$(if ($lines) { $lines } else { $i.Out.Substring(0, [math]::Min(300, $i.Out.Length)) })]"
  } finally {
    & $podman rm -f $ctr $info *> $null
    Remove-Images @($img)
  }
}
