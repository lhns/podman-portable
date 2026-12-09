# Runs in the openresty image: a Lua handler that loops long enough for LuaJIT to compile it, then the server in the foreground.
cat > /etc/nginx/conf.d/default.conf <<'CONF'
server {
  listen 80;
  location /lua {
    default_type text/plain;
    content_by_lua_block {
      local jit = require "jit"
      local s = 0
      for i = 1, 20000000 do s = (s + i * 7) % 1000003 end
      ngx.say("LUA sum=", s, " jit=", tostring(jit.status()), " ", jit.version)
    }
  }
}
CONF
exec openresty -g 'daemon off;'
