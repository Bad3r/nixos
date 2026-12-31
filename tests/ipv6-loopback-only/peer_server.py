import pathlib
import socket
import threading

v6_log = pathlib.Path("/run/peer-v6-conns")
v6_log.write_text("0\n")
lock = threading.Lock()
count = 0

def make_v4_socket():
    sock = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
    sock.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    sock.bind(("0.0.0.0", 18080))
    sock.listen(16)
    return sock

def make_v6_socket():
    sock = socket.socket(socket.AF_INET6, socket.SOCK_STREAM)
    sock.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    sock.setsockopt(socket.IPPROTO_IPV6, socket.IPV6_V6ONLY, 1)
    sock.bind(("fd00:db8::2", 18080))
    sock.listen(16)
    return sock

def serve_v4(sock):
    while True:
        conn, _ = sock.accept()
        conn.sendall(b"ok-v4\n")
        conn.close()

def serve_v6(sock):
    global count
    while True:
        conn, _ = sock.accept()
        with lock:
            count += 1
            v6_log.write_text(f"{count}\n")
        conn.sendall(b"ok-v6\n")
        conn.close()

# Bind both sockets before starting threads so a tentative-address
# bind error exits the process and triggers systemd Restart=on-failure.
s4 = make_v4_socket()
s6 = make_v6_socket()
t4 = threading.Thread(target=serve_v4, args=(s4,), daemon=True)
t6 = threading.Thread(target=serve_v6, args=(s6,), daemon=True)
t4.start()
t6.start()
t4.join()
t6.join()
