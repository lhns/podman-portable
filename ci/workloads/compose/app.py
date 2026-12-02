# Stdlib HTTP server: GET / checks postgres (SSLRequest answered with S or N) and redis (RESP PING -> +PONG) by service name.
import json, socket
from http.server import BaseHTTPRequestHandler, HTTPServer

def pg():
    with socket.create_connection(('postgres', 5432), timeout=5) as s:
        s.sendall(bytes([0, 0, 0, 8, 4, 210, 22, 47]))
        return s.recv(1) in (b'S', b'N')

def redis():
    with socket.create_connection(('redis', 6379), timeout=5) as s:
        s.sendall(b'*1\r\n$4\r\nPING\r\n')
        return s.recv(16).startswith(b'+PONG')

class H(BaseHTTPRequestHandler):
    def do_GET(self):
        r = {}
        for n, f in (('pg', pg), ('redis', redis)):
            try: r[n] = 'ok' if f() else 'bad reply'
            except Exception as e: r[n] = 'error: %r' % e
        b = json.dumps(r).encode()
        self.send_response(200)
        self.send_header('Content-Type', 'application/json')
        self.send_header('Content-Length', str(len(b)))
        self.end_headers()
        self.wfile.write(b)

HTTPServer(('0.0.0.0', 8080), H).serve_forever()
