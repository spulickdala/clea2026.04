"""Synthetic offline HTTP fixture; never used by production code."""
import http.server
import json
import os
import pathlib
import sys

root = pathlib.Path(sys.argv[1])
counts = {}

class Handler(http.server.BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def do_GET(self):
        path = self.path.split('?')[0]
        counts[path] = counts.get(path, 0) + 1
        (root / 'counts.json').write_text(json.dumps(counts))
        if path == '/robots.txt':
            body = ('User-agent: *\nDisallow: /forbidden\nSitemap: http://127.0.0.1:%s/sitemap.xml\n' % self.server.server_port).encode()
            status, mime = 200, 'text/plain'
        elif path == '/sitemap.xml':
            body = ('<?xml version="1.0"?><urlset xmlns="http://www.sitemaps.org/schemas/sitemap/0.9"><url><loc>http://127.0.0.1:%s/from-sitemap</loc></url></urlset>' % self.server.server_port).encode()
            status, mime = 200, 'application/xml'
        elif path == '/start':
            body = b'<a href="/reports">Annual reports</a><a href="/retry.pdf">Annual Report copy 2010-11</a><a href="/forbidden">Annual report forbidden</a><a href="http://example.org/outside">Annual report external</a><a href="/offsite">Annual report redirect offsite</a>'
            status, mime = 200, 'text/html'
        elif path == '/reports':
            body = b'<a href="/redirect">Shire of Example Annual Report 2010-11</a><a href="/draft.pdf">Draft Annual Report 2010-11</a><a href="/retry.pdf">Annual Report 2010-11 copy</a><a href="/missing?id=2011">Annual Report 2010-11 unavailable</a>'
            status, mime = 200, 'text/html'
        elif path == '/redirect':
            self.send_response(302)
            self.send_header('Location', '/final.pdf')
            self.end_headers()
            return
        elif path == '/offsite':
            self.send_response(302)
            self.send_header('Location', 'http://example.org/outside')
            self.end_headers()
            return
        elif path == '/retry.pdf' and counts[path] == 1:
            self.send_response(429)
            self.send_header('Retry-After', '0')
            self.end_headers()
            return
        elif path in ('/final.pdf', '/draft.pdf', '/retry.pdf', '/from-sitemap'):
            body = (root / 'annual.pdf').read_bytes()
            status, mime = 200, 'application/pdf'
        else:
            status, mime, body = 404, 'text/plain', b'missing'
        self.send_response(status)
        self.send_header('Content-Type', mime)
        self.send_header('Content-Length', str(len(body)))
        self.end_headers()
        self.wfile.write(body)

server = http.server.ThreadingHTTPServer(('127.0.0.1', 0), Handler)
(root / 'port.txt').write_text(str(server.server_address[1]) + '\n')
(root / 'pid.txt').write_text(str(os.getpid()) + '\n')
server.serve_forever()
