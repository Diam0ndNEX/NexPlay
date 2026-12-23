#!/usr/bin/env python3
"""The download server of the in-app checks (NexPlay/SimChecks.swift): three slow ZIPs, one that drops the connection half
way (once; the next request goes on with Range), and a web page. Prints its address and runs until it is stopped.

Usage: check_server.py [port]"""
import io
import os
import re
import socket
import sys
import time
import zipfile
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer


def game(name):
    out = io.BytesIO()
    with zipfile.ZipFile(out, 'w', zipfile.ZIP_STORED) as z:
        z.writestr(name + '/index.html', '<!DOCTYPE html><title>%s</title><canvas></canvas><script>1</script>' % name)
        z.writestr(name + '/data.bin', os.urandom(3_000_000))
    return out.getvalue()


FILES = {'/slow1.zip': game('Check One'), '/slow2.zip': game('Check Two'), '/slow3.zip': game('Check Three'), '/drops.zip': game('Check Four')}
dropped = []


class Handler(BaseHTTPRequestHandler):
    protocol_version = 'HTTP/1.1'

    def log_message(self, text, *args):
        print('[server] ' + text % args, flush=True)

    def do_GET(self):
        if self.path == '/page':
            body = b'<html><body>Click to download</body></html>'
            self.send_response(200)
            self.send_header('Content-Type', 'text/html')
            self.send_header('Content-Length', str(len(body)))
            self.end_headers()
            self.wfile.write(body)
            return
        data = FILES.get(self.path)
        if data is None:
            self.send_error(404)
            return
        start = 0
        wanted = re.match(r'bytes=(\d+)-', self.headers.get('Range') or '')
        if wanted:
            start = int(wanted.group(1))
            self.send_response(206)
            self.send_header('Content-Range', 'bytes %d-%d/%d' % (start, len(data) - 1, len(data)))
        else:
            self.send_response(200)
        self.send_header('Content-Type', 'application/zip')
        self.send_header('Accept-Ranges', 'bytes')
        self.send_header('ETag', '"%s"' % self.path)
        self.send_header('Last-Modified', 'Wed, 23 Dec 2026 00:00:00 GMT')
        self.send_header('Content-Length', str(len(data) - start))
        self.end_headers()
        step = 100_000
        for at in range(start, len(data), step):
            if self.path == '/drops.zip' and not dropped and at > len(data) // 2:
                dropped.append(1)
                # shutdown, not close: the handler keeps other references to the socket, and the app would wait for ever.
                self.connection.shutdown(socket.SHUT_RDWR)
                self.close_connection = True
                return
            self.wfile.write(data[at:at + step])
            time.sleep(0.05)


server = ThreadingHTTPServer(('127.0.0.1', int(sys.argv[1]) if len(sys.argv) > 1 else 0), Handler)
print('http://127.0.0.1:%d' % server.server_address[1], flush=True)
server.serve_forever()
