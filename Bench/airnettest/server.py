#!/usr/bin/env python3
"""server.py PORT DIR: ranges on 127.0.0.1 with a shared link speed. /rate/N bytes a second (0: free), /stall, /go, /down (every
connection closed, 503 from then on), /up, /count, /reset."""
import os, re, sys, threading, time, socket
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
S = {"sent": 0, "asked": 0, "stall": False, "down": False, "rate": 0, "next": 0.0}; L = threading.Lock()
class H(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"
    def log_message(self, *a): pass
    def say(self, t):
        self.send_response(200); self.send_header("Content-Length", str(len(t))); self.end_headers(); self.wfile.write(t.encode())
    def do_GET(self):
        w = self.path.split("/")
        if w[1] == "count": return self.say(f"{S['sent']} {S['asked']}")
        if w[1] == "reset": S.update(sent=0, asked=0); return self.say("ok")
        if w[1] == "rate": S.update(rate=int(w[2])); return self.say("ok")
        if w[1] in ("stall", "go"): S["stall"] = w[1] == "stall"; return self.say("ok")
        if w[1] in ("down", "up"): S["down"] = w[1] == "down"; return self.say("ok")
        if S["down"]: return self.send_error(503)
        p = os.path.join(sys.argv[2], os.path.basename(self.path))
        if not os.path.isfile(p): return self.send_error(404)
        n = os.path.getsize(p); a, b = 0, n - 1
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
                while S["stall"]: time.sleep(0.02)
                if S["down"]: self.close_connection = True; self.connection.shutdown(socket.SHUT_RDWR); return
                d = f.read(min(32768, left))
                if not d: return
                if S["rate"]:
                    with L:
                        at = max(time.time(), S["next"]); S["next"] = at + len(d) / S["rate"]
                    if at > time.time(): time.sleep(at - time.time())
                try: self.wfile.write(d)
                except OSError: return
                left -= len(d)
                with L: S["sent"] += len(d)
class Server(ThreadingHTTPServer):
    daemon_threads = True
    def handle_error(self, *a): pass
Server(("127.0.0.1", int(sys.argv[1])), H).serve_forever()
