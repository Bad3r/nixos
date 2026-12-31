import os
import socket
import socketserver
import sys
import threading
import time

role, host, port = sys.argv[1], sys.argv[2], int(sys.argv[3])

class Echo(socketserver.StreamRequestHandler):
    def handle(self):
        for line in self.rfile:
            self.wfile.write(line)

if role == "echo-server":
    socketserver.ThreadingTCPServer.allow_reuse_address = True
    socketserver.ThreadingTCPServer((host, port), Echo).serve_forever()
elif role == "udp-echo-server":
    server = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    server.bind((host, port))
    while True:
        data, peer = server.recvfrom(64)
        server.sendto(data, peer)
elif role == "push-server":
    server = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    server.bind((host, port))
    _, peer = server.recvfrom(64)
    while True:
        server.sendto(b"p", peer)
        time.sleep(0.2)
else:
    log = open(sys.argv[4], "a", buffering=1)
    # Sending ends hold off while this file exists.
    pause = sys.argv[4].removesuffix(".log") + ".pause"
    if role.startswith("stream-"):
        # Either end sends unprompted and logs what it reads.
        if role == "stream-server":
            stream, _ = socket.create_server((host, port)).accept()
        else:
            stream = socket.create_connection((host, port), timeout=2)
            stream.settimeout(None)

        def send():
            while True:
                if not os.path.exists(pause):
                    stream.sendall(b"x\n")
                time.sleep(0.2)

        threading.Thread(target=send, daemon=True).start()
        for _ in stream.makefile("rb"):
            log.write("ok\n")
        sys.exit()
    if role == "udp-sink":
        sink = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        sink.bind((host, port))
        while True:
            sink.recv(64)
            log.write("leak\n")
    if role == "udp-pinger":
        # Keeps sending whether or not echoes come back.
        pinger = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        pinger.settimeout(0.5)
        while True:
            if os.path.exists(pause):
                time.sleep(0.2)
                continue
            pinger.sendto(b"x", (host, port))
            try:
                pinger.recv(64)
                log.write("ok\n")
            except TimeoutError:
                pass
            time.sleep(0.2)
    if role == "echo-client":
        stream = socket.create_connection((host, port), timeout=2).makefile("rwb")
        while True:
            stream.write(b"x\n")
            stream.flush()
            assert stream.readline() == b"x\n"
            log.write("ok\n")
            time.sleep(0.2)
    client = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    client.sendto(b"hi", (host, port))
    while True:
        client.recv(64)
        log.write("ok\n")
