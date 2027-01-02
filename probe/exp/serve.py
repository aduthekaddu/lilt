import socket, threading
def tcp(f, a):
    s = socket.socket(f, socket.SOCK_STREAM); s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    if f == socket.AF_INET6: s.setsockopt(socket.IPPROTO_IPV6, socket.IPV6_V6ONLY, 1)
    s.bind((a, 8766)); s.listen(50)
    while True: s.accept()[0].close()
def udp(f, a):
    s = socket.socket(f, socket.SOCK_DGRAM)
    if f == socket.AF_INET6: s.setsockopt(socket.IPPROTO_IPV6, socket.IPV6_V6ONLY, 1)
    s.bind((a, 8767))
    while True:
        d, w = s.recvfrom(10); s.sendto(b"y", w)
for t in (tcp, udp):
    for f, a in ((socket.AF_INET, "0.0.0.0"), (socket.AF_INET6, "::")): threading.Thread(target=t, args=(f, a)).start()
