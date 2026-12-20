"""Observe a disposable emulator from the other end of both network paths."""
import collections
import http.server
import os
from pathlib import Path
import ssl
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
violations = set()
lock = threading.Lock()
canary = 'EV_LAB_CANARY_417'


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
    elif name in ('control', 'switch', 'reconnect', 'off', 'loss', 'revoke', 'background', 'rotation', 'close'):
        script = f"""
            fetch('/stream/{name}').then(r=>r.text()).catch(()=>{{}});
            setInterval(()=>fetch('/tick/{name}',{{cache:'no-store'}}).catch(()=>{{}}),250);
        """
    else:
        return b''
    return f"""<!doctype html><body>Fixture<script>
        (async()=>{{ {script}
        document.title='ok-{name}'; }})().catch(()=>document.title='failed');
        </script></body>""".encode()


class Server(http.server.ThreadingHTTPServer):
    def get_request(self):
        # The handshake runs on a request thread, never on the accept loop.
        sock, addr = super().get_request()
        with lock:
            connections[ROUTES.get(addr[0], 'direct'), self.server_address[0]] += 1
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
            super().handle()
        except (ConnectionError, TimeoutError, ssl.SSLError):
            pass

    def do_GET(self):
        name = self.path.lstrip('/')
        route = ROUTES.get(self.client_address[0], 'direct')
        with lock:
            events[route, name, self.command] += 1
            if route == 'direct' and name not in ('control', 'tick/control', 'stream/control', 'calibrate'):
                violations.add('direct')
            if self.server.server_address[0] != PRIMARY or name in ('popup', 'outside', 'cleartext'):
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
            self.send_response(200)
            self.send_header('Content-Type', 'text/plain')
            self.end_headers()
            key = name.split('/')[1]
            with lock:
                active[key] += 1
            try:
                while True:
                    self.wfile.write(b'x' * 1024)
                    time.sleep(0.1)
            finally:
                with lock:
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
    if name == 'unbound':
        until(lambda: count('direct', 'tick/control') >= 2, 'direct control not observed')
        print('CONTROL: ordinary WebView continued directly after unbind', flush=True)
    elif name == 'guarded':
        with lock:
            check(connections['direct', PRIMARY] >= 2, 'direct calibration')
            print('CONTROL TCP', dict(connections), 'old stream still open:', bool(active['control']), flush=True)
            connections.clear()
    elif name == 'resume':
        adb('shell', 'am', 'start', '-n', ACTIVITY)
    elif name.startswith('end_'):
        step = name[4:]
        if step == 'loss':
            subprocess.run(['sudo', 'ip', 'link', 'set', 'wg-lab', 'up'], check=True)
        if step != 'loss':
            until(lambda: not active[step], 'stream not closed: ' + step)
        route = 'A' if step in ('close', 'rotation', 'background', 'switch') else 'B'
        ticks = count(route, 'tick/' + step)
        # Four more scheduled requests would be visible if the page survived.
        time.sleep(1.2)
        check(ticks == count(route, 'tick/' + step), 'late ticks: ' + step)
        check(not count('B' if route == 'A' else 'A', 'tick/' + step), 'cross-profile ticks')
        status = 'peer offline, client aborted' if step == 'loss' else 'server saw stream close'
        print(f'OBSERVED {step}: tunnel={route} ticks={ticks} {status}, quiet window', flush=True)
    else:
        route = 'A' if name in ('control', 'close', 'rotation', 'background', 'switch') else 'B'
        until(lambda: active[name] and count(route, 'tick/' + name) >= 2, 'missing live stream: ' + name)
        if name == 'background':
            adb('shell', 'input', 'keyevent', 'HOME')
        elif name == 'loss':
            subprocess.run(['sudo', 'ip', 'link', 'set', 'wg-lab', 'down'], check=True)
        elif name == 'revoke':
            adb('shell', 'appops', 'set', APP, 'ACTIVATE_VPN', 'ignore')
    adb('shell', 'run-as', APP, 'touch', 'files/' + name)


def run(tmp):
    context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
    context.load_cert_chain(tmp / 'tls.pem', tmp / 'tls.key')
    for host, port in [(PRIMARY, 8443), (OUTSIDE, 8443), (OUTSIDE, 8080)]:
        server = Server((host, port), Fixture)
        server.ssl = context if port == 8443 else None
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
                if not event.startswith(('WAIT ', 'ENV ', 'PASS ', 'FEATURE ', 'DONE', 'FAIL ', 'NAV ', 'ERROR ', 'VPN ')):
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
    with lock:
        check(all(connections[k, PRIMARY] for k in ('A', 'B')), 'missing VPN path')
        check(not connections['direct', PRIMARY] and not any(k[1] == OUTSIDE for k in connections),
              'unexpected TCP connection')
    check(not violations, 'violations: ' + ','.join(sorted(violations)))
    print('PASS redirects, POST body, no guarded direct requests, forbidden requests, auth or cookie log marker')


if __name__ == '__main__':
    check(os.environ.get('GITHUB_REF') == 'refs/heads/lab/erovoice-webview-vpn', 'lab branch only')
    try:
        run(Path(os.environ['RUNNER_TEMP']) / 'webview-lab')
    finally:
        with lock:
            print('Trace counts', {k: events[k, 'trace', 'GET'] for k in ('direct', 'A', 'B')})
            print('TCP counts since last reset', dict(connections))
            print('Violations', sorted(violations))
