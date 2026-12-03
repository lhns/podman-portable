# Can a pull killed mid-unpack leave a layer that the store counts as complete but that lacks files (gvisor-windows node
# fs-layer-missing-files)? Per kill point: remove the images, start a pull, kill runsc.exe (what Windows does to an engine
# that runs out of memory) at a time or when the store records its k-th layer, restart the engine, run the image (which
# pulls what is missing and reuses the layers the store counts as complete), and compare against a clean pull:
# - every path inside the container, with the size of each regular file;
# - the number of entries in each layer's diff folder on Windows, by the layer's diff digest.
# The store's layers.json at each kill is kept in Out\kill-*.json.
# The engine's storage folder is /var/lib/containers; the store (graphroot) is its storage subfolder.
$storage = "$env:LOCALAPPDATA\podman-portable\instances\default\storage\storage"
$list = 'find / -xdev \( -path /proc -o -path /sys -o -path /dev -o -path /run -o -path /tmp -o -path /etc/hosts -o -path /etc/hostname -o -path /etc/resolv.conf -o -path /etc/mtab \) -prune -o ! -type f -print -o -type f -exec stat -c "%n %s" {} + | sort'
function Layers {
  # One record per layer (ConvertFrom-Json returns the JSON array as one object).
  try { @((Get-Content -Raw "$storage\overlay-layers\layers.json" -ErrorAction Stop | ConvertFrom-Json) | ForEach-Object { $_ }) } catch { @() }
}
# Entries in each layer's diff folder, by diff digest (only layers the store counts as complete).
function Diff-Counts {
  $m = @{}
  foreach ($l in Layers) {
    if ($l.flags -and $l.flags.incomplete) { continue }
    $m[$l.'diff-digest'] = @(Get-ChildItem -LiteralPath "$storage\overlay\$($l.id)\diff" -Recurse -Force -ErrorAction SilentlyContinue).Count
  }
  $m
}
# Every podman call is bounded: a call that hangs is killed and reported, so one stuck iteration cannot eat the job.
function PodmanT([int]$sec, [string[]]$a) {
  $j = Start-Job { param($p, $a) (& $p @a 2>&1) -join "`n" } -ArgumentList $podman, $a
  if (Wait-Job $j -Timeout $sec) { $o = Receive-Job $j; Remove-Job $j -Force; return $o }
  Stop-Job $j; Remove-Job $j -Force
  Get-Process podman -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
  "TIMEOUT: podman $($a -join ' ') after $sec s"
}
# The paths only: a run that pulls first also prints the pull's progress.
# NTFS directory symlinks (links to directories) in each layer's diff folder, by diff digest: the entries whose removal
# failed before gvisor-windows results 3s.
function Dir-Links {
  $m = @{}
  foreach ($l in Layers) {
    $m[$l.'diff-digest'] = @(Get-ChildItem -LiteralPath "$storage\overlay\$($l.id)\diff" -Recurse -Force -ErrorAction SilentlyContinue | Where-Object { $_.PSIsContainer -and ($_.Attributes -band [IO.FileAttributes]::ReparsePoint) }).Count
  }
  $m
}
function Listing([string]$image) { ((PodmanT 300 @('run', '--rm', $image, 'sh', '-c', $list)) -split "`n" | Where-Object { $_ -match '^/' -or $_ -match '^TIMEOUT' }) -join "`n" }
function Kill-Engine { Get-Process runsc -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue }
function Remove-Images { $null = PodmanT 120 @('rmi', '-af'); $null = PodmanT 120 @('image', 'prune', '-af') }
$deadline = (Get-Date).AddMinutes(60)

# Per image: a clean pull as the reference, then the kill points. alpine:3.20 is a reference only (the dev VM's broken
# layers were Alpine's). nginx:alpine comes before python:3.12-slim, whose Debian layers hold directory links: a build
# without the gvisor-windows 3r fix cannot restart after removing those, so its nginx points still count.
$images = 'mirror.gcr.io/library/alpine:3.20', 'mirror.gcr.io/library/nginx:alpine', 'mirror.gcr.io/library/python:3.12-slim'
# Kill points: ms after the pull started, or layer:k[+ms] (k-th layer record in the store, plus a delay).
$rnd = [Random]::new()
# A pull of these takes 3 to 16 s in CI; the layers are written in its last seconds.
$points = @('layer:1', 'layer:1+100', 'layer:2', 'layer:2+150', 'layer:3', 'layer:4', 'layer:4+100', 'layer:5', 'layer:6', 'layer:7', 'layer:8',
  '1500', '2500', '3000', '3500', '4500') + @(1..6 | ForEach-Object { "$($rnd.Next(1500, 6000))" })
$i = 0
foreach ($img in $images) {
  $short = $img.Split('/')[-1]
  Remove-Images
  if (-not (Pull $img)) { continue }
  $ref = @{ list = Listing $img; counts = Diff-Counts }
  $n = ($ref.list -split "`n").Count
  $dl = Dir-Links
  Check "reference-$short" ($n -gt 100) "$n paths, layers (diff digest = entries / directory links): $(($ref.counts.GetEnumerator() | ForEach-Object { "$($_.Key.Substring(7, 12))=$($_.Value)/$($dl[$_.Key])" }) -join ' ')"
  $ref.list | Set-Content "$Out\ref-$($short -replace ':', '_').txt"
  # Removing the image must leave a store the engine can open again: with directory links in a layer, the removal failed
  # and Podman's next start refused the store (gvisor-windows results 3s).
  Remove-Images
  $up = Restart-Engine
  $o = PodmanT 120 @('info', '--format', '{{.Store.GraphDriverName}}')
  Check "restart-after-removing-$short" ($up -and $o -notmatch 'TIMEOUT|Error') "engine up: $up; podman info: $o"
  if ($img -match 'alpine:3.20') { continue }
  foreach ($pt in $points) {
    if ((Get-Date) -gt $deadline) { Skip 'deadline' "stopped before kill point ${pt} of ${short}: the time budget is spent"; break }
    $i++
    Log "kill point $i $pt"
    $name = "kill-$i-$($short -replace ':', '_')-$($pt -replace '[:+]', '_')"
    Remove-Images
    $p = Start-Process $podman -ArgumentList 'pull', '-q', $img -PassThru -NoNewWindow -RedirectStandardOutput "$Work\pull.out" -RedirectStandardError "$Work\pull.err"
    $t = Get-Date
    if ($pt -match '^layer:(\d+)(?:\+(\d+))?$') {
      $k = [int]$Matches[1]; $extra = if ($Matches[2]) { [int]$Matches[2] } else { 0 }
      $d = (Get-Date).AddSeconds(90)
      while ((Get-Date) -lt $d -and -not $p.HasExited -and (Layers).Count -lt $k) { Start-Sleep -Milliseconds 50 }
      if ($extra) { Start-Sleep -Milliseconds $extra }
    } else { Start-Sleep -Milliseconds ([int]$pt) }
    $at = [int]((Get-Date) - $t).TotalMilliseconds
    $pullDone = $p.HasExited
    Kill-Engine
    if (-not $p.WaitForExit(30000)) { $p | Stop-Process -Force -ErrorAction SilentlyContinue }
    $ls = Layers
    Copy-Item "$storage\overlay-layers\layers.json" "$Out\$name.json" -ErrorAction SilentlyContinue
    $state = "killed at $at ms (pull already done: $pullDone); store at the kill: $($ls.Count) layers, incomplete $(@($ls | Where-Object { $_.flags -and $_.flags.incomplete }).Count)"
    if (-not (Restart-Engine)) { Check $name $false "$state; the engine did not restart"; continue }
    $raw = PodmanT 300 @('run', '--rm', $img, 'sh', '-c', $list)
    $got = (($raw -split "`n") | Where-Object { $_ -match '^/' }) -join "`n"
    if (-not $got -and $raw -match 'toomanyrequests|too many requests|TLS handshake|i/o timeout') {
      Infra $name "$state; the re-pull was refused by the registry: $(($raw -split "`n" | Select-Object -Last 2) -join ' / ')"
      continue
    }
    $c = Diff-Counts
    $a = $ref.list -split "`n"; $b = $got -split "`n"
    $sa = [Collections.Generic.HashSet[string]]::new([string[]]$a); $sb = [Collections.Generic.HashSet[string]]::new([string[]]$b)
    $missing = @($a | Where-Object { -not $sb.Contains($_) }); $extraP = @($b | Where-Object { -not $sa.Contains($_) })
    $bad = @($ref.counts.GetEnumerator() | Where-Object { $c.ContainsKey($_.Key) -and $c[$_.Key] -ne $_.Value } | ForEach-Object { "$($_.Key.Substring(7, 12)): $($c[$_.Key]) of $($_.Value)" })
    $ok = $missing.Count -eq 0 -and $extraP.Count -eq 0 -and $bad.Count -eq 0
    if (-not $ok) { $raw | Set-Content "$Out\$name-output.txt" }
    Check $name $ok "$state; after the restart: $($b.Count) paths, missing $($missing.Count) [$(($missing | Select-Object -First 8) -join ', ')], unexpected $($extraP.Count) [$(($extraP | Select-Object -First 4) -join ', ')]; diff folders short: [$($bad -join ', ')]$(if (-not $got) { '; output: ' + (($raw -split "`n" | Select-Object -Last 2) -join ' / ') })"
  }
}
