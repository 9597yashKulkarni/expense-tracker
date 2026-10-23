#!/usr/bin/env python3
"""Serve build/web with caching disabled so every reload shows the latest build.

Usage (from apps/flutter):
  flutter build web --release --pwa-strategy=none --no-web-resources-cdn \
    --dart-define=API_BASE=http://127.0.0.1:4000
  python3 tool/serve_web.py [port]
"""
import functools
import http.server
import os
import sys

PORT = int(sys.argv[1]) if len(sys.argv) > 1 else 8088
ROOT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "build", "web")


class NoCacheHandler(http.server.SimpleHTTPRequestHandler):
    def end_headers(self):
        self.send_header("Cache-Control", "no-store, max-age=0")
        super().end_headers()


handler = functools.partial(NoCacheHandler, directory=os.path.abspath(ROOT))
with http.server.ThreadingHTTPServer(("127.0.0.1", PORT), handler) as httpd:
    print(f"Serving {os.path.abspath(ROOT)} on http://127.0.0.1:{PORT}")
    httpd.serve_forever()
