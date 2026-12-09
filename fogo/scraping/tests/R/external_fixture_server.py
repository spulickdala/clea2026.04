"""Synthetic external-document hosts, served only on loopback."""
import json
import os
import sys
from http.server import BaseHTTPRequestHandler, HTTPServer
from pathlib import Path
from urllib.parse import urlsplit

root = Path(sys.argv[1])
counts = {}


class Handler(BaseHTTPRequestHandler):
    def do_GET(self):
        path = self.path
        host = self.headers['Host'].split(':')[0]
        key = host + path
        counts[key] = counts.get(key, 0) + 1
        (root / 'counts.json').write_text(json.dumps(counts))
        port = self.server.server_port
        cdn = f'http://cdn.test:{port}'
        other = f'http://second.test:{port}'
        status, kind = 200, 'text/html'
        headers = {}
        if path == '/seed-redirect':
            status, body = 301, b''
            headers['Location'] = cdn + '/seed-intermediate'
        elif path == '/seed-intermediate':
            status, body = 302, b''
            headers['Location'] = other + '/seed-home'
        elif path == '/seed-home':
            body = b'<html><h1>SYNTHETIC council home</h1></html>'
        elif host == 'council.test' and path == '/':
            body = (f'<a href="{cdn}/download?id=annual">Annual Report 2010-11</a>'
                    f'<a href="{cdn}/viewer?id=financial">Financial Statements 2010-11</a>'
                    f'<a href="{cdn}/redirect-report">Annual Report 2011</a>'
                    f'<a href="{cdn}/private-report.pdf">Annual Report private</a>'
                    f'<a href="{cdn}/loop?id=0">Annual Report viewer chain</a>'
                    f'<a href="{cdn}/empty-viewer">Annual Report unavailable viewer</a>'
                    f'<a href="{cdn}/unrelated">Other archive report news</a>').encode()
        elif path == '/empty-viewer':
            body = b'<p>Requires JavaScript</p><a href="/navigation">Home</a>'
        elif path == '/viewer?id=financial':
            body = (f'<iframe src="{other}/content?id=financial"></iframe>'
                    f'<a href="{cdn}/navigation">Next archive</a>').encode()
        elif urlsplit(path).path in ('/download', '/content', '/final.pdf'):
            body, kind = (root / 'annual.pdf').read_bytes(), 'application/pdf'
        elif path == '/redirect-report':
            status, body = 302, b''
            headers['Location'] = other + '/final.pdf'
        elif path == '/private-report.pdf':
            status, body = 302, b''
            headers['Location'] = f'http://127.0.0.1:{port}/secret.pdf'
        elif path.startswith('/loop?id='):
            n = int(path.split('=')[1])
            body = f'<iframe src="{cdn}/loop?id={n + 1}"></iframe>'.encode()
        else:
            body = b'<a href="/crawl-the-entire-cdn">Annual reports archive</a>'
        self.send_response(status)
        self.send_header('Content-Type', kind)
        self.send_header('Content-Length', str(len(body)))
        for key, val in headers.items():
            self.send_header(key, val)
        self.end_headers()
        self.wfile.write(body)

    def log_message(self, *args):
        pass


server = HTTPServer(('127.0.0.1', 0), Handler)
(root / 'port.txt').write_text(str(server.server_port) + '\n')
(root / 'pid.txt').write_text(str(os.getpid()) + '\n')
server.serve_forever()
