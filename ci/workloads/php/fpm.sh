# Runs in the php-fpm image: enables opcache with the tracing JIT, writes the page, runs php-fpm in the foreground.
docker-php-ext-enable opcache
cat > /usr/local/etc/php/conf.d/zz-wl.ini <<'INI'
opcache.enable=1
opcache.jit_buffer_size=64M
opcache.jit=tracing
INI
mkdir -p /var/www/html
cat > /var/www/html/index.php <<'PHP'
<?php
function work($n) { $s = 0; for ($i = 1; $i <= $n; $i++) { $s = ($s + $i * 7) % 1000003; } return $s; }
$st = function_exists('opcache_get_status') ? opcache_get_status(false) : false;
$oc = ($st && !empty($st['opcache_enabled'])) ? 'on' : 'off';
$jit = ($st && !empty($st['jit']['on'])) ? 'on' : 'off';
echo 'PHP sum=', work(5000000), ' php=', PHP_VERSION, ' opcache=', $oc, ' jit=', $jit, "\n";
PHP
exec php-fpm -F
