# Go + UPX: build an image whose stage 1 compiles a Go program, packs it with `upx --best --lzma` and runs it in a RUN step;
# then run the final image (the packed binary copied into debian-slim).
$Gated = @()
$goImg = 'docker.io/library/golang:1.23.12-bookworm@sha256:167053a2bb901972bf2c1611f8f52c44d5fe7e762e5cab213708d82c421614db'
$debImg = 'docker.io/library/debian:12.15-slim@sha256:e67eeead736ff7bbe258ef088bff683635c561b1fcfefad0806c1df4ab49ce0e'
$tag = 'localhost/wl-goupx:1'
$ctr = 'wl-goupx'
# Pull the bases first (retries, INFRA on a registry failure) so a build failure is the engine's.
$p1 = Pull $goImg; $p2 = Pull $debImg
if ($p1 -and $p2) {
  try {
    $b = Invoke-Timed 480 @('build', '--no-cache', '-t', $tag, '-f', "$WorkloadDir/Containerfile", $WorkloadDir)
    $marker = $b.Out -match 'UPX-RUN-IN-BUILD GOUPX sum=12390 '
    $built = $b.Rc -eq 0
    if (-not $built) { $b.Out | Set-Content "$Out/goupx-build.log" }
    $last = ($b.Out -split '\r?\n' | Where-Object { $_.Trim() } | Select-Object -Last 3) -join ' / '
    # BuildKit (stock docker) may hide the RUN output, so the marker is only noted; a failing RUN fails the build anyway.
    Result 'goupx-build' $built "exit $($b.Rc) in $($b.Secs) s; RUN marker in the build output: $marker; last lines: [$last]"
    if ($built) {
      & $podman rm -f $ctr *> $null
      $r = Invoke-Timed 120 @('run', '--rm', '--name', $ctr, $tag)
      Result 'goupx-run' ($r.Rc -eq 0 -and $r.Out -match 'GOUPX sum=12390 go=go1\.23') "exit $($r.Rc) in $($r.Secs) s: [$($r.Out)]; expected sum 12390"
    }
  } finally {
    & $podman rm -f $ctr *> $null
    Remove-Images @($tag, $goImg, $debImg)
    & $podman image prune -f *> $null
  }
}
