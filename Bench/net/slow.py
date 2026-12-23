# slow.py port dir MBps latency_ms log : a range server with one shared speed limit; logs bytes sent; "stall" file in dir makes it stop sending
import os,re,sys,threading,time
from http.server import BaseHTTPRequestHandler,ThreadingHTTPServer
rate=float(sys.argv[3])*1e6; lat=float(sys.argv[4])/1000; lock=threading.Lock(); nxt=[time.time()]; sent=[0]; reqs=[0]; os.chdir(sys.argv[2])
class H(BaseHTTPRequestHandler):
    protocol_version="HTTP/1.1"
    def log_message(s,*a): pass
    def do_GET(s):
        if s.path=="/stats": b=("%d %d"%(sent[0],reqs[0])).encode(); s.send_response(200); s.send_header("Content-Length",str(len(b))); s.end_headers(); s.wfile.write(b); return
        p=s.path.lstrip("/").split("?")[0]
        if not os.path.isfile(p): s.send_error(404); return
        n=os.path.getsize(p); m=re.match(r"bytes=(\d+)-(\d*)",s.headers.get("Range","")); a=int(m[1]) if m else 0; b=min(int(m[2]) if m and m[2] else n-1,n-1)
        reqs[0]+=1; time.sleep(lat); s.send_response(206 if m else 200); s.send_header("Content-Type","video/x-matroska"); s.send_header("Accept-Ranges","bytes")
        if m: s.send_header("Content-Range",f"bytes {a}-{b}/{n}")
        s.send_header("Content-Length",str(b-a+1)); s.end_headers()
        try:
            with open(p,"rb") as f:
                f.seek(a); left=b-a+1
                while left>0:
                    while os.path.exists("stall"): time.sleep(0.05)
                    d=f.read(min(65536,left))
                    with lock: t=max(nxt[0],time.time()); nxt[0]=t+len(d)/rate
                    w=t-time.time()
                    if w>0: time.sleep(w)
                    s.wfile.write(d); left-=len(d); sent[0]+=len(d)
        except OSError: s.close_connection=True
ThreadingHTTPServer(("127.0.0.1",int(sys.argv[1])),H).serve_forever()
