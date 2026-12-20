"""Observe a disposable emulator from the other end of both network paths."""
import collections
import http.server
import os
from pathlib import Path
import socket
import ssl
import struct
import subprocess
import threading
import time

APP = 'com.noirero.lab.webview'
ACTIVITY = APP + '/com.meteor.kikoeruflutter.Lab'
PRIMARY = '192.0.2.1'
OUTSIDE = '192.0.2.2'
ROUTES = {'10.88.0.2': 'A', '10.88.0.3': 'B'}
events = collections.Counter()
connections = collections.Counter()
active = collections.Counter()
acked = collections.Counter()
streams = {}
timed_out = set()
datagrams = collections.Counter()
violations = set()
lock = threading.Lock()
canary = 'EV_LAB_CANARY_417'
transitions = ('close', 'rotation', 'background', 'switch', 'reconnect', 'loss', 'off', 'revoke')
steps = ('control',) + transitions + tuple('static_' + step for step in transitions)
ports = {8443: 'interactive', 8444: 'control', 8445: 'trace', 8446: 'scriptless'}
phase = 'startup'
direct_attempts = collections.Counter()


def adb(*args, data=None):
    return subprocess.check_output(['adb', *args], input=data, timeout=15)


def check(ok, message):
    if not ok:
        raise RuntimeError(message)


def until(condition, message):
    deadline = time.monotonic() + 12
    while not condition():
        check(time.monotonic() < deadline, message)
        time.sleep(0.05)


def page(name):
    scripts = {
        'other': "document.cookie='provider=OTHER; Secure; Path=/'; localStorage.tag='OTHER'",
        'seed': f"""if (document.cookie || localStorage.tag) throw Error();
            document.cookie='session={canary}; Secure; Path=/'; localStorage.tag='{canary}'""",
        'verify': f"if(document.cookie!='session={canary}' || localStorage.tag!='{canary}') throw Error()",
        'cleared': "if(document.cookie || localStorage.tag) throw Error()",
        'navigation': """
            if (typeof Android!=='undefined' || typeof flutter_inappwebview!=='undefined') throw Error();
            function frame(url) {
              let f=document.createElement('iframe'); f.src=url; document.body.appendChild(f);
            }
            window.open('/popup','newlab');
            frame('/sample');
            frame('lab-blocked://test');
            frame('http://192.0.2.2:8080/cleartext');
            frame('file:///data/data/com.noirero.lab.webview/files/forbidden');
            let a=await fetch('/get');
            let b=await fetch('/post',{method:'POST',body:'fixture'});
            if(await a.text()!='GET' || await b.text()!='POST') throw Error();
            await fetch('/away',{method:'POST',body:'fixture',mode:'no-cors'}).catch(()=>{});
        """,
    }
    if name in ('othercheck', 'otheragain'):
        script = "if(document.cookie!='provider=OTHER' || localStorage.tag!='OTHER') throw Error()"
    elif name == 'second':
        script = ''
    elif name in scripts:
        script = scripts[name]
    elif name in steps:
        # A separate UDP sink for each scenario also catches late packets.
        port = 3478 + steps.index(name)
        rtc = f"""
            if (typeof RTCPeerConnection !== 'undefined') {{
              const pc = window.pc = new RTCPeerConnection({{iceServers:[{{urls:'stun:192.0.2.2:{port}'}}]}});
              pc.createDataChannel('lab');
              pc.createOffer().then(offer=>pc.setLocalDescription(offer)).catch(()=>{{}});
            }}
        """
        if name.startswith('static_'):
            return f"""<!doctype html><title>ok-{name}</title><body>
                <iframe src="/stream/{name}"></iframe>
                <script>fetch('/unexpected-js'); {rtc}</script></body>""".encode()
        script = f"""
            fetch('/stream/{name}').then(r=>r.text()).catch(()=>{{}});
            setInterval(()=>fetch('/tick/{name}',{{cache:'no-store'}}).catch(()=>{{}}),250);
            {rtc}
        """
    else:
        return b''
    return f"""<!doctype html><body>Fixture<script>
        (async()=>{{ {script}
        document.title='ok-{name}'; }})().catch(()=>document.title='failed');
        </script></body>""".encode()


def observe_udp(sock, mode):
    while True:
        _, addr = sock.recvfrom(2048)
        with lock:
            route = ROUTES.get(addr[0], 'direct')
            datagrams[mode, route] += 1
            if mode != 'control':
                violations.add(mode + '_udp_' + route)


def bytes_acked(sock):
    # Linux TCP_INFO: tcpi_bytes_acked follows the two 64-bit pacing rates.
    return struct.unpack_from('=Q', sock.getsockopt(socket.IPPROTO_TCP, socket.TCP_INFO, 128), 120)[0]


def sample(key):
    # Read the kernel at the barrier, not the previous writer-loop sample.
    with lock:
        if key in streams:
            sock, start = streams[key]
            acked[key] = bytes_acked(sock) - start
        return acked[key]


class Server(http.server.ThreadingHTTPServer):
    def get_request(self):
        # The handshake runs on a request thread, never on the accept loop.
        sock, addr = super().get_request()
        with lock:
            lane = ports[self.server_port] if self.server_address[0] == PRIMARY else 'excluded'
            route = ROUTES.get(addr[0], 'direct')
            connections[route, lane] += 1
            if route == 'direct':
                direct_attempts[phase, lane] += 1
        sock.settimeout(12)
        if self.ssl:
            sock = self.ssl.wrap_socket(sock, server_side=True, do_handshake_on_connect=False)
        return sock, addr

    def handle_error(self, request, client_address):
        # Connection resets are expected on teardown. Never dump raw requests.
        with lock:
            violations.add('unexpected_server_error')


class Fixture(http.server.BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def handle(self):
        try:
            if self.server.ssl:
                self.connection.do_handshake()
                if self.client_address[0] not in ROUTES:
                    with lock:
                        direct_attempts[phase, 'TLS-' + ports[self.server.server_port]] += 1
            super().handle()
        except (ConnectionError, TimeoutError, ssl.SSLError):
            pass

    def do_GET(self):
        name = self.path.lstrip('/').split('?', 1)[0]
        route = ROUTES.get(self.client_address[0], 'direct')
        with lock:
            events[route, name, self.command] += 1
            if route == 'direct' and name not in ('control', 'tick/control', 'stream/control', 'calibrate'):
                violations.add('direct')
            if self.server.server_address[0] != PRIMARY or name in ('popup', 'outside', 'cleartext', 'unexpected-js'):
                violations.add('forbidden_destination')
            if self.headers.get('Authorization') or self.headers.get('Proxy-Authorization'):
                violations.add('credentials')
            cookie = self.headers.get('Cookie', '')
            if name in ('othercheck', 'otheragain') and cookie != 'provider=OTHER':
                violations.add('other_cookie')
            if name == 'verify' and cookie != 'session=' + canary:
                violations.add('profile_cookie')
            if name in ('seed', 'cleared', 'navigation') and cookie:
                violations.add('isolation')
        if self.command == 'POST':
            check(self.rfile.read(int(self.headers.get('Content-Length', 0))) == b'fixture', 'POST body')
        if name.startswith('stream/'):
            key = name.split('/')[1]
            self.send_response(200)
            self.send_header('Content-Type', 'text/html' if key.startswith('static_') else 'text/plain')
            self.end_headers()
            self.connection.setsockopt(socket.IPPROTO_TCP, socket.TCP_USER_TIMEOUT, 5000)
            start = bytes_acked(self.connection)
            with lock:
                streams[key] = self.connection, start
                active[key] += 1
            try:
                i = 0
                while True:
                    if key.startswith('static_'):
                        self.wfile.write(f'<img src="/tick/{key}?{i}">'.encode())
                        i += 1
                    self.wfile.write(b'x' * 1024)
                    time.sleep(0.1)
            except TimeoutError:
                with lock:
                    timed_out.add(key)
                raise
            finally:
                with lock:
                    acked[key] = bytes_acked(self.connection) - start
                    del streams[key]
                    active[key] -= 1
        redirects = {'get': '/get-ok', 'post': '/post-ok', 'away': 'https://192.0.2.2:8443/outside'}
        self.send_response((302 if name == 'get' else 307) if name in redirects else 200)
        self.send_header('Cache-Control', 'no-store')
        if name in redirects:
            self.send_header('Location', redirects[name])
        content = page(name)
        kind = 'text/html'
        if name == 'trace':
            # The native check still needs the bound network and an RX increase.
            location = {'A': 'XA', 'B': 'XB'}.get(route, 'ZZ')
            content = f'ip={self.client_address[0]}\nloc={location}\n'.encode()
            kind = 'text/plain'
        elif name in ('get-ok', 'post-ok'):
            content = self.command.encode()
            kind = 'text/plain'
        elif name == 'sample':
            self.send_header('Content-Disposition', 'attachment; filename="lab.bin"')
            content = b'lab sample only'
            kind = 'application/octet-stream'
        self.send_header('Content-Type', kind)
        self.send_header('Content-Length', str(len(content)))
        self.end_headers()
        self.wfile.write(content)

    do_POST = do_GET


def count(route, name, method='GET'):
    with lock:
        return events[route, name, method]


def barrier(name):
    global phase
    phase = name
    action = name.removeprefix('end_').removeprefix('static_')
    route = 'A' if action in ('control', 'close', 'rotation', 'background', 'switch') else 'B'
    if name == 'restore_permission':
        adb('shell', 'appops', 'set', APP, 'ACTIVATE_VPN', 'allow')
    elif name == 'unbound':
        until(lambda: count('direct', 'tick/control') >= 2, 'direct control not observed')
        print('CONTROL: ordinary WebView continued directly after unbind', flush=True)
    elif name == 'guarded':
        with lock:
            check(connections['direct', 'control'] >= 2, 'direct calibration')
            print('CONTROL TCP', dict(connections), 'old stream still open:', bool(active['control']), flush=True)
            connections.clear()
    elif action == 'resume':
        adb('shell', 'am', 'start', '-n', ACTIVITY)
    elif action == 'before_switch':
        step = name.replace('before_', '')
        until(lambda: not active[step], 'stream still open before switch')
        check(step not in timed_out, 'switch timed out before unbind')
        print(f'OBSERVED {step}: server saw stream close before changing VPN', flush=True)
    elif name.startswith('end_'):
        step = name[4:]
        before = sample(step)
        if action == 'loss':
            subprocess.run(['sudo', 'ip', 'link', 'set', 'wg-lab', 'up'], check=True)
        until(lambda: not active[step], 'stream not closed: ' + step)
        if step in timed_out and action not in ('loss', 'revoke'):
            violations.add('no_peer_close_' + step)
        ticks = count(route, 'tick/' + step)
        # Four more scheduled requests would be visible if the page survived.
        time.sleep(1.2)
        check(ticks == count(route, 'tick/' + step), 'late ticks: ' + step)
        if sample(step) != before:
            violations.add('late_ack_' + step)
        check(not count('B' if route == 'A' else 'A', 'tick/' + step), 'cross-profile ticks')
        status = 'server timed out, no new ACKs' if step in timed_out else 'server saw stream close'
        print(f'OBSERVED {step}: tunnel={route} ticks={ticks} {status}, ACK delta={acked[step]-before}', flush=True)
    else:
        until(lambda: active[name] and sample(name) > 0 and count(route, 'tick/' + name) >= 2,
              'missing live stream: ' + name)
        if action == 'background':
            adb('shell', 'input', 'keyevent', 'HOME')
        elif action == 'loss':
            subprocess.run(['sudo', 'ip', 'link', 'set', 'wg-lab', 'down'], check=True)
        elif action == 'revoke':
            adb('shell', 'appops', 'set', APP, 'ACTIVATE_VPN', 'ignore')
    adb('shell', 'run-as', APP, 'touch', 'files/' + name)


def run(tmp):
    context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
    context.load_cert_chain(tmp / 'tls.pem', tmp / 'tls.key')
    for port, mode in enumerate(steps, 3478):
        sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        sock.bind((OUTSIDE, port))
        threading.Thread(target=observe_udp, args=(sock, mode), daemon=True).start()
    for host, port in [(PRIMARY, p) for p in ports] + [(OUTSIDE, 8443), (OUTSIDE, 8080)]:
        server = Server((host, port), Fixture)
        server.ssl = context if port in ports else None
        threading.Thread(target=server.serve_forever, daemon=True).start()
    adb('shell', 'run-as', APP, 'mkdir', '-p', 'files')
    for n in (2, 3):
        adb('shell', '-T', f"run-as {APP} sh -c 'cat > files/{n}.conf'",
            data=(tmp / f'{n}.conf').read_bytes())
    adb('logcat', '-c')
    adb('shell', 'am', 'start', '-n', ACTIVITY)
    with subprocess.Popen(['adb', 'logcat', '-v', 'raw', '-s', 'HiraukanLab:I'],
                          stdout=subprocess.PIPE, text=True) as log:
        try:
            for line in log.stdout:
                event = line.strip()
                if not event.startswith(('WAIT ', 'ENV ', 'PASS ', 'FEATURE ', 'DONE', 'FAIL ', 'NAV ', 'ERROR ', 'VPN ', 'STATE ')):
                    continue
                print(event, flush=True)
                check(not event.startswith('FAIL '), 'Android probe failed')
                if event.startswith('WAIT '):
                    barrier(event.split()[1])
                if event == 'DONE':
                    break
            else:
                raise RuntimeError('missing device verdict')
        finally:
            log.terminate()
    for name, method in [('get-ok', 'GET'), ('post-ok', 'POST'), ('away', 'POST'), ('sample', 'GET')]:
        check(count('A', name, method) > 0, 'missing navigation signal: ' + name)
    check(canary.encode() not in adb('logcat', '-d'), 'cookie marker in logs')
    print('PASS redirects, POST body, attachment observed, cookie marker absent in logcat')
    with lock:
        check(datagrams['control', 'A'] > 0, 'UDP positive control missing')
        check(all(connections[k, lane] for k in ('A', 'B') for lane in ('interactive', 'scriptless', 'trace')),
              'missing VPN path')
        check(not any(k[0] == 'direct' or k[1] == 'excluded' for k in connections),
              'unexpected TCP connection')
    check(not violations, 'violations: ' + ','.join(sorted(violations)))
    print('PASS no guarded direct requests, forbidden requests or auth')


if __name__ == '__main__':
    check(os.environ.get('GITHUB_REF') == 'refs/heads/lab/erovoice-webview-vpn', 'lab branch only')
    try:
        run(Path(os.environ['RUNNER_TEMP']) / 'webview-lab')
    except Exception:
        # Expose only counts; platform logs can contain URLs or headers.
        records = adb('logcat', '-d')
        print('Diagnostic counts', {k: records.count(k.encode()) for k in
              ('FATAL EXCEPTION', 'chromium', 'Activity pause timeout', 'ANR in ' + APP,
               'STATE pause', 'STATE config', 'ERROR main=', 'net::ERR_')})
        print('Cookie marker in logs:', canary.encode() in records)
        raise
    finally:
        with lock:
            print('Trace counts', {k: events[k, 'trace', 'GET'] for k in ('direct', 'A', 'B')})
            print('TCP counts since last reset', dict(connections))
            print('Direct TCP accepts and completed TLS by most recent barrier', dict(direct_attempts))
            print('UDP to excluded destination', dict(datagrams))
            print('Streams with server timeout', sorted(timed_out))
            print('Violations', sorted(violations))
