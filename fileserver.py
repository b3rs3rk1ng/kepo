#!/usr/bin/env python3
# Server estatico minimo para los archivos que Kepo genera y comparte.
# Sirve SOLO archivos por ruta exacta; NO lista directorios (privacidad: el que no
# tiene el link no ve nada). Pensado detras del tunnel cloudflared como files.example.test.
import http.server, os, socketserver

ROOT = os.path.join(os.path.expanduser(os.environ.get("MISSION", "~/kepo")), "public")
PORT = int(os.environ.get("FILES_PORT", "8088"))

class Handler(http.server.SimpleHTTPRequestHandler):
    def __init__(self, *a, **k):
        super().__init__(*a, directory=ROOT, **k)
    def list_directory(self, path):  # nunca listar
        self.send_error(404, "no")
        return None
    def log_message(self, *a):  # silencioso
        pass

os.makedirs(ROOT, exist_ok=True)
with socketserver.ThreadingTCPServer(("127.0.0.1", PORT), Handler) as httpd:
    httpd.serve_forever()
