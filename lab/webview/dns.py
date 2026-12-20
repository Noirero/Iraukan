"""Closed test zone. No recursion or forwarding; count only synthetic questions."""
import os
import re
import socket
import socketserver
import struct
import sys
import threading
import time


def reply(data, resolver, source):
    if len(data) < 17 or data[2] & 128 or data[4:6] != b'\0\1':
        return None
    pos = 12
    labels = []
    while pos < len(data) and data[pos]:
        size = data[pos]
        if size > 63:
            return None
        labels.append(data[pos+1:pos+1+size].lower())
        pos += 1 + size
    if pos + 5 > len(data):
        return None
    qtype, qclass = struct.unpack_from('!HH', data, pos+1)
    record = b''
    code = 3
    if len(labels) == 3 and labels[1:] == [b'lab', b'test']:
        label = labels[0]
        route = {'10.88.0.2': 'A', '10.88.0.3': 'B'}.get(source, 'direct')
        known = re.fullmatch(rb'calibrate|mix|(?:v|blocked)[46]|t[46]-[a-z]+-[0-9]+', label)
        tag = label.decode() if known else 'unexpected'
        print(time.monotonic_ns(), resolver, route, tag, qtype, flush=True)
        if known and qclass == 1:
            code = 0
            only6 = label.startswith((b'v6', b't6', b'blocked6'))
            mixed = label == b'mix' or label.startswith(b't4-')
            if (qtype == 1 and not only6) or (qtype == 28 and (only6 or mixed)):
                suffix = '2' if label.startswith(b'blocked') else '1'
                ip = ('2001:db8:99::' if qtype == 28 else '192.0.2.') + suffix
                addr = socket.inet_pton(socket.AF_INET6 if qtype == 28 else socket.AF_INET, ip)
                record = struct.pack('!HHHIH', 0xc00c, qtype, 1, 0, len(addr)) + addr
    return (data[:2] + struct.pack('!HHHHH', 0x8580 | code, 1, int(bool(record)), 0, 0)
            + data[12:pos+5] + record)


class UDP(socketserver.BaseRequestHandler):
    def handle(self):
        data, sock = self.request
        out = reply(data, self.server.tag, self.client_address[0])
        if out:
            sock.sendto(out, self.client_address)


class TCP(socketserver.StreamRequestHandler):
    timeout = 3

    def handle(self):
        length = self.rfile.read(2)
        if len(length) == 2:
            out = reply(self.rfile.read(int.from_bytes(length, 'big')), self.server.tag, self.client_address[0])
            if out:
                self.wfile.write(struct.pack('!H', len(out)) + out)


if __name__ == '__main__':
    with open(sys.argv[1], 'x') as pid:
        pid.write(str(os.getpid()))
    for ip, tag in [('192.0.2.53', 'underlay'), ('192.0.2.54', 'tunnel')]:
        for server, handler in [(socketserver.UDPServer, UDP), (socketserver.ThreadingTCPServer, TCP)]:
            fixture = server((ip, 53), handler)
            fixture.tag = tag
            threading.Thread(target=fixture.serve_forever, daemon=True).start()
    print('READY')
    threading.Event().wait()
