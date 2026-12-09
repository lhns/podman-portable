# Runs in the nginx image: every request goes to the page in the php-fpm container (found by its name on the user network).
cat > /etc/nginx/conf.d/default.conf <<'CONF'
server {
  listen 80;
  location / {
    include fastcgi_params;
    fastcgi_param SCRIPT_FILENAME /var/www/html/index.php;
    fastcgi_pass wl-php-fpm:9000;
  }
}
CONF
exec nginx -g 'daemon off;'
