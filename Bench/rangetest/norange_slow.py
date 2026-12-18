#!/usr/bin/env python3
"""Ignores Range (always 200, whole file, no Accept-Ranges), throttled to RATE bytes/s. norange_slow.py port dir rate"""
import os, sys, time
from http.server import SimpleHTTPRequestHandler, ThreadingHTTPServer
RATE = int(sys.argv[3])
class H(SimpleHTTPRequestHandler):
    def log_message(self, *a): pass
    def copyfile(self, src, dst):
        while True:
            b = src.read(RATE // 10)
            if not b: break
            try: dst.write(b)
            except (BrokenPipeError, ConnectionResetError): break
            time.sleep(0.1)
os.chdir(sys.argv[2]); ThreadingHTTPServer(("127.0.0.1", int(sys.argv[1])), H).serve_forever()
