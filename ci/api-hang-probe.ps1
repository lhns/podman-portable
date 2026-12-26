# A Windows engine whose API stopped answering (node engine-win-api-hang-after-cp): what tells a dead host listener from a
# failed relay into the sandbox and from a wedged Sentry. Writes <Out>\probe-<Tag>.txt, then ci/exec-timeout-snapshot.ps1
# (goroutine stacks need RUNSC_MEM_DUMP=1 at engine start), then waits up to about 4 minutes (12 tries of up to 20 s) for the API to come back.
# The cheap probes run first, before the snapshot's API calls add connections.
param([Parameter(Mandatory)][string]$Out, [string]$Tag = 'x', [string]$Podman = 'podman', [string]$Pipe = '', [string]$Command = '')
$ErrorActionPreference = 'Continue'
$base = "$env:LOCALAPPDATA\podman-portable\instances\default"
$sock = Join-Path $base 'sock\podman.sock'
$f = Join-Path $Out "probe-$Tag.txt"
function Put([string]$t) { $t | Add-Content $f }
# Raw AF_UNIX connect and GET /_ping on the host socket, 10 s each.
function Raw-Ping {
  $s = [Net.Sockets.Socket]::new([Net.Sockets.AddressFamily]::Unix, [Net.Sockets.SocketType]::Stream, [Net.Sockets.ProtocolType]::Unspecified)
  try {
    $c = $s.ConnectAsync([Net.Sockets.UnixDomainSocketEndPoint]::new($sock))
    if (-not $c.Wait(10000)) { return 'connect: no answer in 10 s' }
    [void]$s.Send([Text.Encoding]::ASCII.GetBytes("GET /_ping HTTP/1.0`r`nHost: d`r`n`r`n"))
    $buf = [byte[]]::new(512); $rt = $s.ReceiveAsync([ArraySegment[byte]]::new($buf), [Net.Sockets.SocketFlags]::None)
    if (-not $rt.Wait(10000)) { return 'connected, sent; no reply in 10 s' }
    if ($rt.Result -eq 0) { return 'connected, sent; EOF without a reply (closed by the forward: its dial into the sandbox failed?)' }
    "reply: $(([Text.Encoding]::ASCII.GetString($buf, 0, $rt.Result) -split "`r?`n")[0])"
  } catch { $m = if ($_.Exception.InnerException) { $_.Exception.InnerException.Message } else { $_.Exception.Message }; "error: $m" } finally { $s.Dispose() }
}
# The same over the named pipe, a listener of its own in runsc.
function Pipe-Ping {
  if (-not $Pipe) { return 'no pipe name' }
  try {
    $np = [IO.Pipes.NamedPipeClientStream]::new('.', $Pipe, [IO.Pipes.PipeDirection]::InOut)
    $np.Connect(10000)
    $b = [Text.Encoding]::ASCII.GetBytes("GET /_ping HTTP/1.0`r`nHost: d`r`n`r`n"); $np.Write($b, 0, $b.Length); $np.Flush()
    $buf = [byte[]]::new(512); $rt = $np.ReadAsync($buf, 0, 512)
    $r = if (-not $rt.Wait(10000)) { 'no reply in 10 s' } elseif ($rt.Result -eq 0) { 'EOF without a reply' } else { "reply: $(([Text.Encoding]::ASCII.GetString($buf, 0, $rt.Result) -split "`r?`n")[0])" }
    $np.Dispose(); $r
  } catch { "error: $($_.Exception.Message)" }
}
function Bounded([string]$exe, [string[]]$a, [int]$sec) {
  $j = Start-Job { param($e, $a) $o = & $e @a 2>&1 | Out-String; "rc $LASTEXITCODE`: $o" } -ArgumentList $exe, $a
  $o = if (Wait-Job $j -Timeout $sec) { Receive-Job $j } else { Stop-Job $j; "TIMEOUT after $sec s" }
  Remove-Job $j -Force; "$o".Trim()
}

Set-Content $f "== $Tag at $(Get-Date -Format o): $Command"
Put "socket file: $(Test-Path $sock) $(if (Test-Path $sock) { (Get-Item $sock).LastWriteTime.ToString('o') })"
Put "raw ping 1: $(Raw-Ping)"
Put "named pipe ping: $(Pipe-Ping)"
Put "curl _ping on the socket: $(Bounded 'curl.exe' @('-s', '--max-time', '10', '-o', '-', '-w', ' http=%{http_code}', '--unix-socket', $sock, 'http://d/_ping') 15)"
Put "processes: $((Get-Process | Where-Object { $_.ProcessName -match '^(runsc|winstub|podman)' } | ForEach-Object { "$($_.ProcessName)/$($_.Id)" }) -join ' ')"
# runsc writes failed accepts and dials of its forwards to stderr, the engine log (gvisor-windows branch forward-accept-retry).
$log = Get-ChildItem (Join-Path $base 'logs') -Filter 'engine-*.err' -ErrorAction SilentlyContinue | Sort-Object LastWriteTime | Select-Object -Last 1
if ($log) { Put "== $($log.Name), runsc lines and the last 15 lines"; Get-Content $log.FullName | Where-Object { $_ -match 'runsc: ' } | Select-Object -Last 20 | ForEach-Object { Put $_ }; Put '--'; Get-Content $log.FullName -Tail 15 | ForEach-Object { Put $_ } }
& "$PSScriptRoot\exec-timeout-snapshot.ps1" -Out $Out -Tag $Tag -Podman $Podman -Command $Command
Put "raw ping 2 (after the snapshot): $(Raw-Ping); named pipe: $(Pipe-Ping)"
# Does it come back by itself?
$back = $false; $t = Get-Date
for ($k = 0; $k -lt 12 -and -not $back; $k++) { $r = Bounded $Podman @('info', '--format', '{{.Host.Arch}}') 15; $back = ($r -match '^rc 0:'); if (-not $back) { Start-Sleep 5 } }
Put "API back by itself: $back after $([int]((Get-Date) - $t).TotalSeconds) s (last: $r); raw ping 3: $(Raw-Ping); named pipe: $(Pipe-Ping)"
Write-Host "api hang probe: $f (API back: $back)"
