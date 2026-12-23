# nfs.py port dir MBps latency_ms : a read-only NFSv3 server on 127.0.0.1 with one shared speed limit, for a real, slow network volume
# (mounted without administrator rights: net/share.sh). "stall" beside this script's dir argument + ".stall" holds every READ.
# SIGUSR1-free: "<dir>.stats" is rewritten each 0.2 s with: bytes read, READ calls.
import os,sys,struct,socket,threading,time
from concurrent.futures import ThreadPoolExecutor
port,root,rate,lat=int(sys.argv[1]),os.path.realpath(sys.argv[2]),float(sys.argv[3])*1e6,float(sys.argv[4])/1000
names=sorted(os.listdir(root)); paths=[root]+[os.path.realpath(os.path.join(root,n)) for n in names]; fds=[None]+[os.open(p,os.O_RDONLY) for p in paths[1:]]
lock=threading.Lock(); nxt=[0.0]; sent=[0]; calls=[0]; stall=root+".stall"
def u(*a): return struct.pack(">%dI"%len(a),*a)
def op(b): return u(len(b))+b+b"\0"*(-len(b)%4)
def fh(i): return op(u(0x46464644,i))
def attr(i):
    s=os.stat(paths[i]); d=i==0
    return u(2 if d else 1,0o555 if d else 0o444,1,os.getuid(),os.getgid())+struct.pack(">QQ",s.st_size,s.st_size)+u(0,0)+struct.pack(">QQ",7,i+2)+u(int(s.st_atime),0,int(s.st_mtime),0,int(s.st_ctime),0)
def pa(i): return u(1)+attr(i)
class X:
    def __init__(s,b): s.b,s.o=b,0
    def i(s): s.o+=4; return struct.unpack_from(">I",s.b,s.o-4)[0]
    def q(s): s.o+=8; return struct.unpack_from(">Q",s.b,s.o-8)[0]
    def op(s): n=s.i(); r=s.b[s.o:s.o+n]; s.o+=n+(-n%4); return r
def nfs(p,x):
    if p==0: return b""
    f=x.op(); i=struct.unpack(">2I",f)[1] if len(f)==8 else 0
    if p==1: return u(0)+attr(i)
    if p==3:
        n=x.op().decode()
        if i==0 and n in names: k=names.index(n)+1; return u(0)+fh(k)+pa(k)+pa(0)
        if n in(".",".."): return u(0)+fh(0)+pa(0)+pa(0)
        return u(2)+pa(0)
    if p==4: return u(0)+pa(i)+u(x.i()&0x23)
    if p==6:
        at,n=x.q(),x.i(); time.sleep(lat)
        while os.path.exists(stall): time.sleep(0.02)
        d=os.pread(fds[i],n,at)
        with lock: t=max(nxt[0],time.time())+len(d)/rate; nxt[0]=t; sent[0]+=len(d); calls[0]+=1
        w=t-time.time()
        if w>0: time.sleep(w)
        return u(0)+pa(i)+u(len(d),1 if at+len(d)>=os.path.getsize(paths[i]) else 0)+op(d)
    if p in(16,17):
        c=x.q(); out=b""
        for k,n in list(enumerate([".",".."]+names))[c:]:
            j=max(0,k-1); out+=u(1)+struct.pack(">Q",j+2)+op(n.encode())+struct.pack(">Q",k+1)+(pa(j)+u(1)+fh(j) if p==17 else b"")
        return u(0)+pa(0)+b"\0"*8+out+u(0,1)
    if p==18: return u(0)+pa(0)+struct.pack(">6Q",1<<42,1<<40,1<<40,1000,1000,1000)+u(0)
    if p==19: return u(0)+pa(0)+u(1<<20,1<<20,4096,1<<16,1<<16,4096,1<<16)+struct.pack(">Q",1<<62)+u(0,1,0x18)
    if p==20: return u(0)+pa(0)+u(1,255,1,1,0,1)
    return u(30)+u(0)*2
def answer(c,wl,b):
    x=X(b); xid=x.i(); x.i(); x.i(); prog,_,p=x.i(),x.i(),x.i(); x.i(); x.op(); x.i(); x.op()
    if prog==100005: r=(u(0)+op(u(0x46464644,0))+u(1,1)) if p==1 else b""
    else: r=nfs(p,x)
    m=u(xid,1,0,0,0,0)+r
    with wl:
        try: c.sendall(u(0x80000000|len(m))+m)
        except OSError: pass
def conn(c):
    wl=threading.Lock(); pool=ThreadPoolExecutor(64); f=c.makefile("rb")
    while True:
        h=f.read(4)
        if len(h)<4: return
        b=f.read(struct.unpack(">I",h)[0]&0x7fffffff); pool.submit(answer,c,wl,b)
def stats():
    while True:
        with open(root+".stats.tmp","w") as f: f.write("%d %d"%(sent[0],calls[0]))
        os.replace(root+".stats.tmp",root+".stats"); time.sleep(0.2)
threading.Thread(target=stats,daemon=True).start()
s=socket.socket(); s.setsockopt(socket.SOL_SOCKET,socket.SO_REUSEADDR,1); s.bind(("127.0.0.1",port)); s.listen()
while True: c,_=s.accept(); c.setsockopt(socket.IPPROTO_TCP,socket.TCP_NODELAY,1); threading.Thread(target=conn,args=(c,),daemon=True).start()
