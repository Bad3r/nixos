import pathlib
import socket

log = pathlib.Path("/run/client-v6-conns")
log.write_text("0\n")
srv = socket.socket(socket.AF_INET6, socket.SOCK_STREAM)
srv.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
srv.setsockopt(socket.IPPROTO_IPV6, socket.IPV6_V6ONLY, 1)
srv.bind(("fd00:db8::1", 18081))
srv.listen(4)
srv.settimeout(10.0)
try:
    conn, _ = srv.accept()
    log.write_text("1\n")
    conn.close()
except TimeoutError:
    pass
finally:
    srv.close()
