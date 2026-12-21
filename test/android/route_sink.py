"""AVD route proof: accept two synthetic TLS ClientHellos, never serve a file."""
import socket

with socket.create_server(("127.0.0.1", 18058)) as server:
    while True:
        with server.accept()[0] as client:
            client.settimeout(5)
            try:
                header = client.recv(5, socket.MSG_WAITALL)
                if header[:1] != b"\x16":
                    continue
                record = client.recv(int.from_bytes(header[3:], "big"), socket.MSG_WAITALL)
                for host in (b"browser.test", b"download.test"):
                    if record[:1] == b"\x01" and b"\x00" + len(host).to_bytes(2, "big") + host in record:
                        print("TLS received:", host.decode(), flush=True)
            except OSError:
                continue
