# Firefox (SpiderMonkey JIT): headless Firefox from the Playwright image screenshots a data: URL whose JS sets the page colour;
# the PNG's first pixel must equal the colour node computes with the same loop (so the JS really ran).
# Gating: the checks that passed in all three Windows modes in two runs (docs/workloads-hard-apps.md).
$Gated = @('firefox-screenshot', 'firefox-js-pixel')
$img = 'mcr.microsoft.com/playwright:v1.49.1-noble@sha256:70e367e0cbf60340a5b5fd562f6247a34eb3196efab9f88a3dd56482d9fe09d2'
$ctr = 'wl-firefox'
function Field($o, [string]$re) { if ($o -match $re) { $Matches[1].Trim() } else { '' } }
if (Pull $img) {
  try {
    & $podman rm -f $ctr *> $null
    # --shm-size: Firefox's content processes share memory through /dev/shm (docker's default is 64 MB)
    $r = Run-ShTimed 240 $img "$WorkloadDir/firefox.sh" @('--name', $ctr, '--shm-size=1g')
    $o = $r.Out
    $who = if ($o -match 'PNG USER ') { 'USER' } else { 'ROOT' }
    $png = Field $o "PNG $who (\d+) "
    $sig = Field $o "PNG $who \d+ ([0-9a-f]+)"
    $tail = ($o -split '\r?\n' | Where-Object { $_ -match '-ERR |missing|none|^TOTAL' } | Select-Object -Last 5) -join ' / '
    $detail = "container exit $($r.Rc) in $($r.Secs) s; ROOT [$(Field $o 'ROOT rc=(\d+)')]$(if ($o -match 'USER rc=') { ", then pwuser [rc $(Field $o 'USER rc=(\d+)')] because root gave no PNG" }); $who PNG $png bytes, first 8 bytes $sig; $tail"
    Result 'firefox-screenshot' ($png -and [int]$png -gt 500 -and $sig -eq '89504e470d0a1a0a') $detail
    $px = Field $o "$who (PIXEL .*)"
    Result 'firefox-js-pixel' ($px -match 'match=1') "$(if ($px) { $px } else { 'no pixel line' }); $tail"
  } finally {
    & $podman rm -f $ctr *> $null
    Remove-Images @($img)
  }
}
