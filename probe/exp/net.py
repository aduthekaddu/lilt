import socket, sys
own4, own6 = sys.argv[1], sys.argv[2]
def tcp(addr, port):
    try:
        infos = socket.getaddrinfo(addr, port, type=socket.SOCK_STREAM)
        s = socket.socket(infos[0][0], socket.SOCK_STREAM); s.settimeout(3); s.connect(infos[0][4]); s.close(); return "OPEN"
    except OSError as e: return "no(%s)" % (e.errno or e)
def udp(addr, port):
    try:
        f = socket.AF_INET6 if ":" in addr else socket.AF_INET
        s = socket.socket(f, socket.SOCK_DGRAM); s.settimeout(1.5)
        a = socket.getaddrinfo(addr, port, f, socket.SOCK_DGRAM)[0][4]
        s.sendto(b"x", a); r = s.recv(10); return "OPEN"
    except OSError as e: return "no(%s)" % (e.errno or e)
out = []
for a in ["127.0.0.1", "127.0.0.2", "0.0.0.0", "::1", "::", "::ffff:127.0.0.1", "::ffff:0.0.0.0", "::127.0.0.1", "64:ff9b::7f00:1", own4, "::ffff:" + own4, own6]:
    if a: out.append("%s tcp %s udp %s" % (a, tcp(a, 8766), udp(a, 8767)))
for a in ["1.1.1.1", "example.com", "::ffff:1.1.1.1"]: out.append("%s tcp %s" % (a, tcp(a, 443)))
print("\n".join(out))
