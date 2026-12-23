# flaky.py port file MBps latency_ms mode : a range server that misbehaves. 127.0.0.1 only. GET /stats: bytes sent, requests.
# modes: ok | drop (a third of the answers cut off part way) | busy (a quarter get 503) | norange (200, whole file) | wrong (another range)
#        shrink (after 40 requests the file has another size) | percon (the speed limit is per connection) | gone (404 after 40 requests)
#        redirect (each request sent on to another path); the file "stall" beside it stops it sending
import os,random,re,sys,threading,time
from http.server import BaseHTTPRequestHandler,ThreadingHTTPServer
path=sys.argv[2]; rate=float(sys.argv[3])*1e6; lat=float(sys.argv[4])/1000; mode=sys.argv[5]; size=os.path.getsize(path); random.seed(7)
stall=sys.argv[6] if len(sys.argv)>6 else "/nonexistent"; lock=threading.Lock(); nxt=[0.0]; sent=[0]; reqs=[0]
class H(BaseHTTPRequestHandler):
    protocol_version="HTTP/1.1"
    def log_message(s,*a): pass
    def end(s,code,extra=()):
        s.send_response(code); [s.send_header(*e) for e in extra]; s.send_header("Content-Length","0"); s.end_headers()
    def do_GET(s):
        if s.path=="/stats": b=("%d %d"%(sent[0],reqs[0])).encode(); s.send_response(200); s.send_header("Content-Length",str(len(b))); s.end_headers(); s.wfile.write(b); return
        reqs[0]+=1; k=reqs[0]; time.sleep(lat)
        if mode=="redirect" and not s.path.startswith("/r/"): s.end(302,[("Location","/r"+s.path)]); return
        if mode=="busy" and random.random()<.25: s.end(503); return
        if mode=="gone" and k>40: s.end(404); return
        n=size-(4096 if mode=="shrink" and k>40 else 0)
        m=re.match(r"bytes=(\d+)-(\d*)",s.headers.get("Range","")); a=int(m[1]); b=min(int(m[2] or n-1),n-1)
        if mode=="norange": a,b=0,n-1; s.send_response(200)
        else:
            if mode=="wrong": a+=4096
            s.send_response(206); s.send_header("Content-Range",f"bytes {a}-{b}/{n}")
        s.send_header("Content-Length",str(b-a+1)); s.end_headers()
        left=b-a+1; stop=random.randrange(left) if mode=="drop" and random.random()<.34 else -1; mine=[0.0]
        try:
            with open(path,"rb") as f:
                f.seek(a)
                while left>0:
                    while os.path.exists(stall): time.sleep(0.02)
                    if stop>=0 and b-a+1-left>=stop: s.close_connection=True; s.connection.close(); return
                    d=f.read(min(65536,left)); c=mine if mode=="percon" else nxt
                    with lock: t=max(c[0],time.time()); c[0]=t+len(d)/rate
                    w=t-time.time()
                    if w>0: time.sleep(w)
                    s.wfile.write(d); left-=len(d); sent[0]+=len(d)
        except (OSError,ValueError): s.close_connection=True
class S(ThreadingHTTPServer): daemon_threads=True; request_queue_size=64
S(("127.0.0.1",int(sys.argv[1])),H).serve_forever()
