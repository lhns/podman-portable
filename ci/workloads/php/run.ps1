# PHP: php-fpm + nginx over a user network (opcache JIT), then WordPress + MariaDB with compose.
# Gating: the checks that passed in all three Windows modes in two runs (docs/workloads-hard-apps.md).
$Gated = @('php-fpm-nginx-page', 'php-jit-on', 'php-clean-stop-nginx', 'php-clean-stop-fpm', 'php-wordpress-install-page')
$fpmImg = 'docker.io/library/php:8.3.37-fpm-alpine@sha256:1180fcd9c96923142c08b3bb6b7fac865dbf3c802fc9f42982e5323aedee97a8'
$ngxImg = 'docker.io/library/nginx:1.27.5-alpine@sha256:65645c7bb6a0661892a8b03b89d0743208a18dd2f3f17a54ef4b76fb8e2f2a10'
$wpImg = 'docker.io/library/wordpress:6.9.4-php8.3-apache@sha256:5d2c212561c4b5442ebc4d98933a9cbadcf3dee8888ed3fd9ed44667c27cc905'
$dbImg = 'docker.io/library/mariadb:11.4.14@sha256:221c31c85c2243416cd7067326bc803694243bcf1d1edd3e655bee3e3124a476'
$net = 'wl-php'; $fpm = 'wl-php-fpm'; $ngx = 'wl-php-nginx'
function Log-Tail([string]$name) { ((& $podman logs --tail 3 $name 2>&1 | Out-String).Trim() -replace '\s*[\r\n]+\s*', ' / ') }

# --- (a) php-fpm + nginx
$p1 = Pull $fpmImg; $p2 = Pull $ngxImg
if ($p1 -and $p2) {
  try {
    & $podman network rm $net *> $null
    & $podman network create $net *> $null
    $nrc = $LASTEXITCODE
    $o = Start-Sh $fpm $fpmImg "$WorkloadDir/fpm.sh" @('--network', $net)
    $rc1 = $LASTEXITCODE
    $o2 = Start-Sh $ngx $ngxImg "$WorkloadDir/nginx.sh" @('--network', $net, '-p', '127.0.0.1:18100:80')
    $rc2 = $LASTEXITCODE
    $r = if ($rc1 -eq 0 -and $rc2 -eq 0) { Get-Http 'http://127.0.0.1:18100/' 120 'PHP sum=' } else { $null }
    $ok = $r -and $r.Ok -and $r.Body -match 'PHP sum=735 php=8\.3\.' 
    $sf = Ctr-State $fpm; $sn = Ctr-State $ngx
    $d = if ($r) { "HTTP $($r.Code) after $($r.Secs) s: [$($r.Body)]" } else { "start failed: network rc $nrc, fpm rc $rc1 $($o.Trim()), nginx rc $rc2 $($o2.Trim())" }
    Result 'php-fpm-nginx-page' $ok "$d; expected sum 735; fpm $sf [$(Log-Tail $fpm)]; nginx $sn [$(Log-Tail $ngx)]"
    # The JIT flag as an info line of its own.
    Result 'php-jit-on' ($r -and $r.Body -match 'opcache=on jit=on') "page said: [$(if ($r) { $r.Body } else { 'no page' })]"
    foreach ($c in $ngx, $fpm) {
      $t = Get-Date
      & $podman stop -t 20 $c *> $null
      $rc = $LASTEXITCODE; $secs = [int]((Get-Date) - $t).TotalSeconds; $st = Ctr-State $c
      Result "php-clean-stop-$($c -replace '^wl-php-', '')" ($rc -eq 0 -and $secs -lt 20) "stop exit $rc in $secs s; then $st"
    }
  } finally {
    & $podman rm -f $ngx $fpm *> $null
    & $podman network rm $net *> $null
  }
}
Remove-Images @($fpmImg, $ngxImg)

# --- (b) WordPress + MariaDB (compose); the installer page needs the database up, so it answers 200 only then
$p1 = Pull $wpImg; $p2 = Pull $dbImg
if ($p1 -and $p2) {
  $f = "$WorkloadDir/compose.yaml"
  try {
    $up = Invoke-Timed 300 @('compose', '-f', $f, '-p', 'wlwp', 'up', '-d') $docker
    $r = if ($up.Rc -eq 0) { Get-Http 'http://127.0.0.1:18101/wp-admin/install.php' 180 'WordPress' } else { $null }
    $d = if ($r) { "HTTP $($r.Code) after $($r.Secs) s: [$(($r.Body -replace '\s+', ' ').Substring(0, [math]::Min(120, $r.Body.Length)))]" } else { "compose up exit $($up.Rc) after $($up.Secs) s: $($up.Out)" }
    $logs = & $docker compose -f $f -p wlwp logs --no-color --tail 60 2>&1 | Out-String
    $logs | Set-Content "$Out/compose-wlwp.log"
    $tail = ($logs.Trim() -split '\r?\n' | Select-Object -Last 3) -join ' / '
    Result 'php-wordpress-install-page' ($r -and $r.Ok) "$d; compose log tail: [$tail]"
  } finally {
    & $docker compose -f $f -p wlwp down -v *> $null
    Remove-Images @($wpImg, $dbImg)
  }
}
