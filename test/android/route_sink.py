"""AVD route proof: accept two synthetic TLS ClientHellos, never serve a file."""
import socket

hosts = (b"browser.test", b"download.test")
received = set()
with socket.create_server(("127.0.0.1", 18058)) as server, \
        socket.create_server(("127.0.0.1", 18059)) as receipt:
    while True:
        with server.accept()[0] as client:
            client.settimeout(5)
            try:
                # A timed recv can return only the first TCP fragment.
                with client.makefile("rb") as stream:
                    header = stream.read(5)
                    if len(header) != 5 or header[0] != 0x16:
                        continue
                    size = int.from_bytes(header[3:], "big")
                    record = stream.read(size)
                if len(record) != size or record[:1] != b"\x01":
                    continue
                for host in hosts:
                    if b"\x00" + len(host).to_bytes(2, "big") + host in record:
                        print("TLS received:", host.decode(), flush=True)
                        received.add(host)
                        break
            except OSError:
                continue
        # Let the emulator change VPN only after both names reached this runner.
        if len(received) == len(hosts):
            with receipt.accept()[0] as client:
                client.sendall(b"Y")
            received.clear()
