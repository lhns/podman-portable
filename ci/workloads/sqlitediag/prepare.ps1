# The native Windows floor of the sqlite diagnosis, as the runner's admin before the engine starts: the same scripts under
# Windows Python on the runner's disk (SQLite's Windows VFS: LockFileEx, FlushFileBuffers, no directory sync).
# Writes <check> <detail> lines to -Out\native.txt; run.ps1 reports them.
param([string]$Out, [string]$Tools, [string]$Work)
$sq = "$PSScriptRoot\..\sqlite"
$d = "$Work\native"
New-Item -ItemType Directory -Force $d | Out-Null
$py = (Get-Command python).Source
$r = @("python $(& $py -c 'import sqlite3, sys; print(sys.version.split()[0], sqlite3.sqlite_version)')")
foreach ($m in 'DELETE', 'WAL') {
  Remove-Item "$d\solo.db*" -Force -ErrorAction SilentlyContinue
  & $py "$sq\sqlw.py" init "$d\solo.db" $m | Out-Null
  $r += "solo-$m $(& $py "$sq\sqlw.py" write "$d\solo.db" $m 500 A immediate)"
}
$r += "steps $(& $py "$sq\steps.py" $d 300)"
foreach ($c in @(@('DELETE', 'immediate'), @('DELETE', 'auto'), @('WAL', 'immediate'))) {
  $db = "$d\two-$($c[0])-$($c[1]).db"
  & $py "$sq\sqlw.py" init $db $c[0] | Out-Null
  $t = Get-Date
  $p = foreach ($w in 'A', 'B') { Start-Process $py -ArgumentList "`"$sq\sqlw.py`"", 'write', "`"$db`"", $c[0], 2000, $w, $c[1] -NoNewWindow -PassThru -RedirectStandardOutput "$d\$w.txt" }
  $p | Wait-Process -Timeout 900
  $o = (Get-Content "$d\A.txt", "$d\B.txt") -join ' / '
  $r += "two-writers-$($c[0])-$($c[1]) $([math]::Round(((Get-Date) - $t).TotalSeconds)) s: $o; $(& $py "$sq\sqlw.py" check $db $c[0])"
}
$r | Tee-Object "$Out\native.txt"
