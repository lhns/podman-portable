# Headless Chromium (Playwright image) in the sandbox: JIT-heavy page (prime sieve), screenshot, /dev/shm sizes, sandbox flag.
$img = 'mcr.microsoft.com/playwright:v1.49.1-noble'
$t = Get-Date
$pulled = Pull $img
Skip 'chromium-pull' "pull took $([int]((Get-Date) - $t).TotalSeconds) s"
if ($pulled) {
  $dir = "$Share\chromium"
  New-Item -ItemType Directory -Force $dir | Out-Null
  Copy-Item "$WorkloadDir\page.html" "$dir\page.html" -Force
  Remove-Item "$dir\shot.png" -Force -ErrorAction SilentlyContinue
  $mount = @('-v', "${ShareGuest}:/share")
  function Run-Chrome([string]$mode, [string[]]$extra = @()) {
    $sw = [Diagnostics.Stopwatch]::StartNew()
    $o = Run-Sh $img "$WorkloadDir\chrome.sh" (@('-e', "MODE=$mode") + $mount + $extra)
    $rc = $LASTEXITCODE
    [pscustomobject]@{ Out = $o; Rc = $rc; Secs = [math]::Round($sw.Elapsed.TotalSeconds, 1) }
  }
  function Field($o, [string]$re) { if ($o -match $re) { $Matches[1].Trim() } else { '' } }
  $threads = @{}

  $r = Run-Chrome 'dump'
  $r.Out
  $res = Field $r.Out 'RESULT-LINE (RESULT \d+)'
  $threads.dump = Field $r.Out 'THREADS max (\d+)'
  Check 'chromium-jit-result' ($res -eq 'RESULT 348513') "dump-dom: [$res], container exit $($r.Rc), chrome $(Field $r.Out 'MODE dump rc \d+ ms (\d+)') ms, total $($r.Secs) s; $(Field $r.Out 'ERR-TAIL (.*)')"

  $r = Run-Chrome 'shot'
  $r.Out
  $threads.shot = Field $r.Out 'THREADS max (\d+)'
  $png = "$dir\shot.png"
  $okShot = $false; $d = "no file at $png"
  if (Test-Path $png) {
    $bytes = [IO.File]::ReadAllBytes($png)
    $sig = $bytes.Length -ge 8 -and ($bytes[0..7] -join ',') -eq '137,80,78,71,13,10,26,10'
    $okShot = $sig -and $bytes.Length -gt 20KB
    $d = "$($bytes.Length) bytes, PNG signature $sig"
    Copy-Item $png "$Out\shot.png" -Force
  }
  Check 'chromium-screenshot' $okShot "$d; container exit $($r.Rc), $($r.Secs) s; $(Field $r.Out 'ERR-TAIL (.*)')"

  $r = Run-Chrome 'dump'
  $res = Field $r.Out 'RESULT-LINE (RESULT \d+)'
  Check 'chromium-default-shm' ($res -eq 'RESULT 348513') "/dev/shm $(Field $r.Out 'SHM (\d+ MB)'), result [$res], exit $($r.Rc), $($r.Secs) s; $(Field $r.Out 'ERR-TAIL (.*)')"

  $r = Run-Chrome 'dump' @('--shm-size=1g')
  $res = Field $r.Out 'RESULT-LINE (RESULT \d+)'
  Check 'chromium-big-shm' ($res -eq 'RESULT 348513') "--shm-size=1g: /dev/shm $(Field $r.Out 'SHM (\d+ MB)'), result [$res], exit $($r.Rc), $($r.Secs) s; $(Field $r.Out 'ERR-TAIL (.*)')"

  $r = Run-Chrome 'nosandbox'
  $r.Out
  $lines = ($r.Out -split "`n" | Where-Object { $_ -match '^NOSANDBOX' } | ForEach-Object { $_.Trim() }) -join ' / '
  Skip 'chromium-without-no-sandbox' $lines
  Skip 'chromium-threads' "max threads in the container during dump-dom $($threads.dump), during screenshot $($threads.shot)"
}
