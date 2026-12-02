# CPU features: what the guest advertises; binaries built for AVX2 and AVX-512 must give the right sum or die of SIGILL
# (exit 132), never a wrong sum or a hang; numpy/OpenBLAS (CPU-dispatched kernels) must agree across threads and kernels.
if (Pull 'docker.io/library/gcc:14') {
  $o = Run-Sh 'docker.io/library/gcc:14' "$WorkloadDir\vec.sh"
  $o
  $flags = ($o -split "`n" | Where-Object { $_ -match '^GUEST ' }) -join ', '
  Check 'guest-cpuinfo' ($o -match 'GUEST cpus \d+') $flags
  $guestAvx2 = $o -match 'GUEST avx2 yes'
  $sigs = ([regex]::Matches($o, 'signals (\d+)') | ForEach-Object { $_.Groups[1].Value }) -join ' '
  Log "SIGPROF signals handled per binary: $sigs"
  foreach ($b in 'v2', 'v512') {
    if ($o -match "RUN $b exit (\d+)") {
      $rc = [int]$Matches[1]
      # The output of this binary: the lines between the previous RUN line and this one.
      $ok = ($rc -eq 0 -and $o -match 'VEC OK') -or $rc -eq 132
      $why = if ($rc -eq 132) { 'SIGILL (feature missing: clean)' } elseif ($rc -eq 0) { 'correct sums' } elseif ($rc -eq 124) { 'hang (timeout 120 s)' } else { "exit $rc" }
      Check "binary-$b" $ok $why
    } else { Check "binary-$b" $false 'no RUN line (build failed or container died)' }
  }
  if ($o -match 'VEC WRONG') { Check 'vector-state' $false 'wrong sums: upper vector register state lost across context switches' }
}
if (Pull 'docker.io/library/python:3.12-slim') {
  $o = Run-Sh 'docker.io/library/python:3.12-slim' "$WorkloadDir\numpy.sh"
  $o
  if ($o -match 'NUMPY install failed') { Infra 'numpy-install' 'pip install numpy failed' }
  else {
    $runs = [regex]::Matches($o, 'NUMPY run threads=(\d+) core=(\S+) exit (\d+)')
    $sums = [regex]::Matches($o, 'NUMPY sum (\S+)') | ForEach-Object { [double]::Parse($_.Groups[1].Value, [Globalization.CultureInfo]::InvariantCulture) }
    $errs = [regex]::Matches($o, 'NUMPY inv-err (\S+)') | ForEach-Object { [double]::Parse($_.Groups[1].Value, [Globalization.CultureInfo]::InvariantCulture) }
    $exits = $runs | ForEach-Object { "$($_.Groups[1].Value)/$($_.Groups[2].Value)=$($_.Groups[3].Value)" }
    $allOk = $runs.Count -eq 3 -and -not ($runs | Where-Object { $_.Groups[3].Value -ne '0' }) -and @($sums).Count -eq 3
    Check 'numpy-runs' $allOk "exits $($exits -join ' ')"
    if ($allOk) {
      $spread = (($sums | Measure-Object -Maximum).Maximum - ($sums | Measure-Object -Minimum).Minimum) / $sums[0]
      Check 'numpy-agree' ($spread -lt 1e-9) ("relative spread {0:e2} of the sums {1}" -f $spread, ($sums -join ' '))
      Check 'numpy-inverse' (-not ($errs | Where-Object { $_ -gt 1e-6 })) "max |inv(A)A - I| $($errs -join ' ')"
    }
    $d = if ($o -match 'NUMPY dispatch (.*)') { $Matches[1].Trim() } else { '?' }
    Log "numpy dispatch: $d"
    # CPUID runs natively (not virtualized), so a program can see features /proc/cpuinfo hides; a note, not a failure.
    if (-not $guestAvx2 -and $d -match 'AVX2') { Skip 'cpuid-vs-cpuinfo' "/proc/cpuinfo hides avx2, CPUID (numpy dispatch: $d) shows it" }
  }
}
