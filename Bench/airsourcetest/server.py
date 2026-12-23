#!/usr/bin/env python3
"""server.py PORT DIR: ranges of the files in DIR on 127.0.0.1, any path in front of a name; counts what it sends.
/count: bytes sent, requests, the file's size. /reset. /stall: no more data for anyone until /go."""
import os, re, sys, threading, time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
S = {"sent": 0, "asked": 0, "size": 0, "stall": False}; L = threading.Lock()
class H(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"
    def log_message(self, *a): pass
    def say(self, t):
        self.send_response(200); self.send_header("Content-Length", str(len(t))); self.end_headers(); self.wfile.write(t.encode())
    def do_GET(self):
        w = self.path.split("/")[-1]
        if w == "count": return self.say(f"{S['sent']} {S['asked']} {S['size']}")
        if w == "reset": S.update(sent=0, asked=0, stall=False); return self.say("ok")
        if w in ("stall", "go"): S["stall"] = w == "stall"; return self.say("ok")
        p = os.path.join(sys.argv[2], w)
        if not os.path.isfile(p): return self.send_error(404)
        n = os.path.getsize(p); S["size"] = n; a, b = 0, n - 1
        m = re.match(r"bytes=(\d+)-(\d*)", self.headers.get("Range") or "")
        if m: a = int(m[1]); b = min(n - 1, int(m[2])) if m[2] else n - 1
        if a > b: return self.send_error(416)
        self.send_response(206 if m else 200); self.send_header("Content-Length", str(b - a + 1)); self.send_header("Accept-Ranges", "bytes")
        if m: self.send_header("Content-Range", f"bytes {a}-{b}/{n}")
        self.send_header("ETag", '"x"'); self.end_headers()
        with L: S["asked"] += 1
        with open(p, "rb") as f:
            f.seek(a); left = b - a + 1
            while left > 0:
                while S["stall"]: time.sleep(0.05)
                d = f.read(min(65536, left))
                if not d: return
                try: self.wfile.write(d)
                except OSError: return
                left -= len(d)
                with L: S["sent"] += len(d)
class Server(ThreadingHTTPServer):
    def handle_error(self, *a): pass                             # a client that hangs up
Server(("127.0.0.1", int(sys.argv[1])), H).serve_forever()
