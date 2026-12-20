"""Observe a disposable emulator from the other end of both network paths."""
import collections
import http.server
import os
from pathlib import Path
import re
import socket
import ssl
import struct
import subprocess
import threading
import time

APP = 'com.noirero.lab.webview'
ACTIVITY = APP + '/com.meteor.kikoeruflutter.Lab'
PRIMARY = '192.0.2.1'
HOSTS = {PRIMARY: '4', '2001:db8:99::1': '6', '192.0.2.2': 'excluded4', '2001:db8:99::2': 'excluded6'}
ROUTES = {'10.88.0.2': 'A', '10.88.0.3': 'B', '2001:db8:88::2': 'A', '2001:db8:88::3': 'B'}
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
steps = ('close', 'rotation', 'background', 'switch', 'reconnect', 'slow', 'loss', 'watch', 'off', 'revoke', 'grace')
policies = ('one', 'two', 'three', 'stage')
delays = {'fast': 400, 'medium': 1600, 'long': 2500, 'drain': 3600, 'over': 3600, 'busy': 0, 'loss': 0,
          'revoke': 700, 'switch': 700, 'reconnect': 700, 'off': 700}
trials = {p + event: event for p in policies for event in delays}
steps += tuple(trials)
received = set()
costs = {}
cancelled_queue = set()
probe_cost = []
probe_count = 0
flows = collections.defaultdict(set)
starts = {}
last_tick = {}
last_ack = {}
sealed = {}
baseline = {}
finished = set()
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
    links = {'link': '/get', 'popup': '/unexpected-popup', 'away': '/leave', 'onlysix': '/to-six',
             'download': '/sample', 'scheme': 'lab-blocked://test',
             'cleartext': 'http://blocked4.lab.test:8080/outside'}
    if name in links:
        target = 'target="_blank"' if name == 'popup' else ''
        body = f'<a {target} href="{links[name]}">Continue</a>'
    elif name in ('get', 'post'):
        body = (f'<form action="/submit-{name}" method="{name}">'
                '<input type="hidden" name="proof" value="touch"><button>Submit</button></form>')
    elif name == 'denied':
        body = ''.join(f'<img src="https://blocked{v}.lab.test:8446/outside">' for v in '46')
    elif name == 'needsjs':
        body = ('<noscript>JavaScript required. Go back.</noscript>'
                '<button type="button" onclick="location=\'/unexpected-js\'">Needs JavaScript</button>'
                '<script>location="/unexpected-js"</script>')
    elif name in steps:
        body = f'<iframe src="https://mix.lab.test:8446/stream/{name}4"></iframe>'
        body += """<script>fetch('/unexpected-js');
          const pc = new RTCPeerConnection({iceServers:[{urls:'stun:192.0.2.2:3478'}]});
          pc.createDataChannel('lab'); pc.createOffer().then(o=>pc.setLocalDescription(o));</script>"""
    else:
        body = 'Fixture'
    return (f'<!doctype html><meta name="viewport" content="width=device-width"><title>ok-{name}</title>'
            '<style>a,button{position:fixed;inset:0;width:100%;height:100%}</style><body>'
            + body + '</body>').encode()


def observe_udp(sock, mode):
    while True:
        _, addr = sock.recvfrom(2048)
        with lock:
            route = ROUTES.get(addr[0], 'direct')
            datagrams[mode, route] += 1
            violations.add(mode + '_udp_' + route)


def bytes_acked(sock):
    # Linux TCP_INFO: tcpi_bytes_acked follows the two 64-bit pacing rates.
    return struct.unpack_from('=Q', sock.getsockopt(socket.IPPROTO_TCP, socket.TCP_INFO, 128), 120)[0]


def sample(key):
    # Called with lock held. The timestamp is the observation, not a packet timestamp.
    if key in streams:
        sock, start = streams[key]
        value = bytes_acked(sock) - start
        if value != acked[key]:
            last_ack[key] = time.monotonic()
            acked[key] = value
    return acked[key]


def monitor():
    while True:
        with lock:
            for key in streams:
                sample(key)
        time.sleep(0.01)


class Server(http.server.ThreadingHTTPServer):
    def get_request(self):
        # The handshake runs on a request thread, never on the accept loop.
        sock, addr = super().get_request()
        with lock:
            lane = 'trace' if self.server_port == 8445 else HOSTS[self.server_address[0]]
            route = ROUTES.get(addr[0], 'direct')
            connections[route, lane] += 1
            if route == 'direct':
                direct_attempts[phase, lane] += 1
                violations.add('direct_tcp')
            if lane.startswith('excluded'):
                violations.add('excluded_tcp')
            if lane == '6':
                violations.add('ipv6_tcp')
        sock.settimeout(12)
        if self.ssl:
            sock = self.ssl.wrap_socket(sock, server_side=True, do_handshake_on_connect=False)
        return sock, addr

    def handle_error(self, request, client_address):
        # Connection resets are expected on teardown. Never dump raw requests.
        with lock:
            violations.add('unexpected_server_error')


class Server6(Server):
    address_family = socket.AF_INET6


class Fixture(http.server.BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def handle(self):
        try:
            if self.server.ssl:
                self.connection.do_handshake()
            super().handle()
        except (ConnectionError, TimeoutError, ssl.SSLError):
            pass

    def do_GET(self):
        global probe_count
        name = self.path.lstrip('/').split('?', 1)[0]
        route = ROUTES.get(self.client_address[0], 'direct')
        family = HOSTS[self.server.server_address[0]]
        probe = 0
        trial = None
        with lock:
            events[route, name, self.command] += 1
            if name == 'trace' and phase == 'slow':
                probe_count += 1
                probe = probe_count
            if name == 'trace' and phase.removeprefix('fire_') in trials:
                trial = phase.removeprefix('fire_')
                if trial in received or route != expected(trial):
                    violations.add('duplicate_or_misrouted_probe')
                received.add(trial)
            if family != '4':
                violations.add('wrong_family')
            host = self.headers.get('Host')
            if name in ('post', 'submit-post') or name.startswith('stream/'):
                if host != 'mix.lab.test:8446':
                    violations.add('missing_mixed_origin')
            elif name.startswith('tick/'):
                if not re.fullmatch(r't4-[a-z]+-[0-9]+\.lab\.test:8446', host or ''):
                    violations.add('wrong_tick_origin')
            elif name == 'favicon.ico':
                if host not in ('v4.lab.test:8446', 'mix.lab.test:8446'):
                    violations.add('wrong_favicon_origin')
            elif name != 'trace' and host != 'v4.lab.test:8446':
                violations.add('unexpected_host')
            if name.startswith('tick/'):
                last_tick[name[5:]] = time.monotonic()
            if name.startswith(('stream/', 'tick/')):
                key = name.split('/')[1]
                flows[family, route, self.client_address[1]].add(name)
                if family != key[-1] or route != expected(key[:-1]):
                    violations.add('stream_route')
            if name in ('unexpected-popup', 'outside', 'unexpected-js', 'unexpected-six',
                        'unverified', 'disabled', 'manual'):
                violations.add('forbidden_destination')
            if self.headers.get('Authorization') or self.headers.get('Proxy-Authorization'):
                violations.add('credentials')
            cookie = self.headers.get('Cookie', '')
            if name in ('othercheck', 'otheragain') and cookie != 'provider=OTHER':
                violations.add('other_cookie')
            if name == 'verify' and cookie != 'session=' + canary:
                violations.add('profile_cookie')
            if name not in ('othercheck', 'otheragain', 'verify', 'favicon.ico') and cookie:
                violations.add('isolation')
            if name == 'submit-get' and self.path != '/submit-get?proof=touch':
                violations.add('bad_get')
        if self.command == 'POST':
            if self.rfile.read(int(self.headers.get('Content-Length', 0))) != b'proof=touch':
                violations.add('bad_post')
        if name.startswith('stream/'):
            key = name.split('/')[1]
            self.send_response(200)
            self.send_header('Content-Type', 'text/html')
            self.send_header('Cache-Control', 'no-store')
            self.end_headers()
            self.connection.setsockopt(socket.IPPROTO_TCP, socket.TCP_USER_TIMEOUT, 5000)
            start = bytes_acked(self.connection)
            with lock:
                if active[key] or key in last_ack:
                    violations.add('stream_replayed')
                    return
                streams[key] = self.connection, start
                active[key] += 1
            try:
                i = 0
                while True:
                    # Fresh mixed and AAAA-only hosts keep DNS and HTTPS active together.
                    pair = (f'<img src="https://t4-{key[:-1]}-{i}.lab.test:8446/tick/{key}">'
                            f'<img src="https://t6-{key[:-1]}-{i}.lab.test:8446/unexpected-six">')
                    self.wfile.write(pair.encode() + b'x' * 1024)
                    i += 1
                    time.sleep(0.1)
            except TimeoutError:
                with lock:
                    timed_out.add(key)
                raise
            finally:
                with lock:
                    sample(key)
                    del streams[key]
                    active[key] -= 1
        redirects = {'submit-get': 'https://mix.lab.test:8446/post',
                      'submit-post': 'https://v4.lab.test:8446/finish',
                      'to-six': 'https://v6.lab.test:8446/unexpected-six',
                      'leave': 'https://blocked6.lab.test:8446/outside'}
        if probe == 3:
            # Only delay verification. The peer, DNS and browser stream stay live.
            time.sleep(1.6)
        if trial:
            time.sleep(delays[trials[trial]] / 1000)
        self.send_response((307 if name == 'submit-post' else 302) if name in redirects else 200)
        self.send_header('Cache-Control', 'no-store')
        if name in ('other', 'seed'):
            marker = 'provider=OTHER' if name == 'other' else 'session=' + canary
            self.send_header('Set-Cookie', marker + '; Secure; HttpOnly; Path=/')
        if name in redirects:
            self.send_header('Location', redirects[name])
        content = page(name)
        kind = 'text/html'
        if name == 'trace':
            # The native check still needs the bound network and an RX increase.
            location = {'A': 'XA', 'B': 'XB'}.get(route, 'ZZ')
            content = f'ip={self.client_address[0]}\nloc={location}\n'.encode()
            kind = 'text/plain'
        elif name.startswith('tick/'):
            content = b''
            kind = 'image/png'
        elif name == 'sample':
            self.send_header('Content-Disposition', 'attachment; filename="lab.bin"')
            content = b'lab sample only'
            kind = 'application/octet-stream'
        self.send_header('Content-Type', kind)
        self.send_header('Content-Length', str(len(content)))
        try:
            self.end_headers()
            self.wfile.write(content)
        finally:
            if probe or trial:
                # Linux TCP_INFO, encrypted TCP bytes at write, excluding IP/WG overhead.
                info = self.connection.getsockopt(socket.IPPROTO_TCP, socket.TCP_INFO, 208)
                rx = struct.unpack_from('=Q', info, 128)[0]
                tx = struct.unpack_from('=Q', info, 200)[0]
                with lock:
                    if trial:
                        costs[trial] = rx, tx
                    else:
                        probe_cost.append((rx, tx))
                delay = delays[trials[trial]] if trial else (1600 if probe == 3 else 0)
                print(f'PROBE {trial or probe} delay_ms={delay} received={rx} sent={tx}', flush=True)

    do_POST = do_GET


def capture_windows(raw, boundary):
    # Keep every frame spanning the installation boundary in the guarded window.
    check(raw[:4] in (b'\xd4\xc3\xb2\xa1', b'\xa1\xb2\xc3\xd4'), 'pcap format')
    endian = '<' if raw[0] == 0xd4 else '>'
    pos = split = 24
    while pos < len(raw):
        size = struct.unpack_from(endian + 'I', raw, pos + 8)[0]
        pos += 16 + size
        if pos <= boundary:
            split = pos
    check(pos == len(raw) and 0 <= boundary <= len(raw), 'incomplete pcap')
    return raw[:split], raw[:24] + raw[split:]


def packets(raw, rule):
    return subprocess.check_output(['tcpdump', '-nntt', '-r', '-', rule], input=raw,
                                   stderr=subprocess.PIPE, text=False).decode().splitlines()


def summarize(raw, window, calibration, marks, known):
    hits = collections.Counter()
    for ip, lane in {**HOSTS, '192.0.2.54': 'tunnel_dns'}.items():
        for line in packets(raw, 'dst host ' + ip):
            # Only fixed labels, ports and relative times may leave this runner.
            delta = float(line.split()[0]) - calibration
            phase = next((tag for offset, tag in reversed(marks) if offset <= delta), 'pre_control')
            endpoints = re.search(r'([\da-f:.]+)\.(\d+) > ' + re.escape(ip) + r'\.(\d+):', line)
            source, target, match = 'unknown', '-', 'unmatched'
            if endpoints:
                source = ROUTES.get(endpoints[1], 'other')
                target = endpoints[3]
                match = known.get((lane, source, endpoints[2]), 'unmatched')
            length = re.search(r'length (\d+)', line)
            kind = next((k for k in ('Flags [S]', 'Flags [R', 'Flags [', 'UDP', 'ICMP6', 'ICMP', 'ARP')
                         if k in line), 'other')
            hits[lane, kind, target, length[1] if length else '?', source, match, phase, round(delta, 2)] += 1
    print('UNDERLAY', window, 'count', sum(hits.values()), 'IP/type/port/length/src-profile/flow/phase/sec',
          dict(hits.most_common(20)))
    return hits


def check_capture():
    # Inspect the closed emulator capture locally. Never print packet contents.
    tmp = Path(os.environ['RUNNER_TEMP']) / 'webview-lab'
    boot, raw = capture_windows((tmp / 'underlay.pcap').read_bytes(), int((tmp / 'before-install').read_text()))
    control = raw.lower().count(b'\x09calibrate\x03lab\x04test\x00')
    other = raw.lower().count(b'\x03lab\x04test\x00') - control
    print('UNDERLAY bytes before/after install', len(boot), len(raw)-24, 'calibration markers', control,
          'other lab DNS markers', other)
    times = [float(line.split()[0]) for line in packets(raw, 'udp dst port 53')
             if 'calibrate.lab.test.' in line.lower()]
    check(control > 0 and times, 'missing underlay positive control')
    marks = [(float(t), tag) for t, tag in (line.split() for line in (tmp / 'marks').read_text().splitlines())]
    marks = [(t - marks[0][0], tag) for t, tag in marks]
    known = {}
    if (tmp / 'flows').exists():
        for line in (tmp / 'flows').read_text().splitlines():
            family, route, port, alias = line.split()
            known[family, route, port] = alias
    summarize(boot, 'before-install', times[0], [], {})
    hits = summarize(raw, 'installed', times[0], marks, known)
    completed = {tag[4:] for _, tag in marks if tag.startswith('end_')}
    print('UNDERLAY per transition', {step: sum(n for hit, n in hits.items()
          if hit[-2].split('_')[-1] == step) for step in steps if step in completed})
    check(packets(raw, 'udp dst port 51820'), 'missing WireGuard transport control')
    check(not other and not hits, 'direct synthetic traffic on underlay')


def expected(step):
    if step in trials:
        return 'A' if trials[step] in ('reconnect', 'off') else 'B'
    return 'A' if step in ('close', 'rotation', 'background', 'switch') else 'B'


def snapshot(step):
    with lock:
        k = step + '4'
        return {k: (events[expected(step), 'tick/' + k, 'GET'], sample(k))}


def restore_peer():
    subprocess.run(['sudo', 'ip', 'link', 'set', 'wg-lab', 'up'], check=True)
    # Linux normally drops IPv6 addresses on link-down. Verify the return route
    # to the synthetic client, not just the IPv4 trace used by VpnRuntime.
    if b'2001:db8:88::1/64' not in subprocess.check_output(['ip', '-6', 'addr', 'show', 'dev', 'wg-lab']):
        print('RESTORE re-adding IPv6 address lost at link-down', flush=True)
        subprocess.run(['sudo', 'ip', '-6', 'addr', 'add', '2001:db8:88::1/64', 'dev', 'wg-lab', 'nodad'], check=True)
    for family, endpoint in [('-4', '10.88.0.3'), ('-6', '2001:db8:88::3')]:
        check(b'dev wg-lab' in subprocess.check_output(['ip', family, 'route', 'get', endpoint]), 'missing WG return route')
    print('RESTORE dual-stack WG routes verified', flush=True)


def dns_report(tmp, complete):
    counts = collections.Counter()
    covered = set()
    controls = set()
    for line in (tmp / 'dns.log').read_text().splitlines():
        if line == 'READY':
            continue
        stamp, resolver, route, label, kind = line.split()
        counts[resolver, route, kind] += 1
        if label == 'calibrate':
            check(resolver == 'underlay' and route == 'direct', 'bad DNS control')
            continue
        if resolver != 'tunnel' or route == 'direct' or label.startswith(('blocked', 'unexpected')):
            violations.add('dns_' + route)
        if label in ('mix', 'v6'):
            controls.add((label, kind))
        if label.startswith('t'):
            family, step, seq = label.split('-')
            if route != expected(step):
                violations.add('dns_wrong_tunnel')
            if seq == '0':
                covered.add((step, family, kind))
            elif kind != '1':
                violations.add('non_a_browser_query')
            if step in sealed and int(stamp) > sealed[step]:
                violations.add('late_dns_' + step)
        elif kind == '28' and label not in ('mix', 'v6'):
            violations.add('unexpected_aaaa')
    print('DNS (resolver, path, type)', dict(counts), 'mixed/only6 coverage', len(covered), flush=True)
    if complete:
        check(counts['underlay', 'direct', '1'] and controls == {(h, q) for h in ('mix', 'v6') for q in ('1', '28')},
              'redirect DNS coverage')
        check(covered == {(s, f, q) for s in steps for f in ('t4', 't6') for q in ('1', '28')}, 'stream DNS coverage')
        check(sum(n for (resolver, _, q), n in counts.items() if resolver == 'tunnel' and q == '28')
              == 2 + 2 * len(steps), 'unexpected AAAA beyond controls')


def barrier(name):
    global phase
    phase = name
    if name == 'calibration':
        print('CONTROL underlay DNS before enabling WebView', flush=True)
    elif name == 'no_script_retry':
        time.sleep(1.2)
    elif name.startswith('restore_'):
        adb('shell', 'appops', 'set', APP, 'ACTIVATE_VPN', 'allow')
    elif name.startswith('fire_'):
        step = name[5:]
        until(lambda: step in received, 'no in-flight native request: ' + step)
        check(step not in costs and active[step+'4'], 'missed overlap: ' + step)
        starts[step] = time.monotonic()
        if trials[step] == 'revoke':
            adb('shell', 'appops', 'set', APP, 'ACTIVATE_VPN', 'ignore')
            check(b'ignore' in adb('shell', 'appops', 'get', APP, 'ACTIVATE_VPN'), 'revocation not applied')
            print(f'TRIGGER {step} command_ms={(time.monotonic()-starts[step])*1000:.1f}', flush=True)
    elif name.startswith('live_'):
        step = name[5:]
        released = time.monotonic()
        until(lambda: last_tick[step+'4'] > released, 'no traffic after verification: ' + step)
    elif name == 'resume':
        adb('shell', 'am', 'start', '-n', ACTIVITY)
    elif name.startswith('sealed_'):
        step = name[7:]
        sealed[step] = time.monotonic_ns()
        baseline[step] = snapshot(step)
    elif name.startswith('end_'):
        step = name[4:]
        if step in ('loss', 'watch') or trials.get(step) == 'loss':
            restore_peer()
        until(lambda: not any(active[k] for k in baseline[step]), 'stream not closed: ' + step)
        time.sleep(1.2)
        for key, (ticks, total) in snapshot(step).items():
            before, size = baseline[step][key]
            if key in timed_out and trials.get(step, step) not in ('loss', 'watch', 'revoke', 'grace'):
                violations.add('no_peer_close_' + key)
            if ticks != before or total != size:
                violations.add('after_gate_' + key)
            start = starts[step]
            print(f'OBSERVED {key} tunnel={expected(step)} ticks={ticks} '
                  f'last_tick_ms={(last_tick[key]-start)*1000:.1f} last_ack_ms={(last_ack[key]-start)*1000:.1f} '
                  f'seal_ms={(sealed[step]/1e9-start)*1000:.1f} '
                  f'late_ticks={ticks-before} late_ack_bytes={total-size}', flush=True)
        finished.add(step)
    else:
        check(name in steps, 'unknown transition')
        until(lambda: all(active[k] and n >= 2 and b > 0 for k, (n, b) in snapshot(name).items()),
              'missing live mixed-origin IPv4 stream: ' + name)
        starts[name] = time.monotonic()
        if name == 'background':
            adb('shell', 'input', 'keyevent', 'HOME')
        elif name in ('loss', 'watch') or trials.get(name) == 'loss':
            subprocess.run(['sudo', 'ip', 'link', 'set', 'wg-lab', 'down'], check=True)
        elif name in ('revoke', 'grace'):
            adb('shell', 'appops', 'set', APP, 'ACTIVATE_VPN', 'ignore')
        if name in ('loss', 'watch', 'revoke', 'grace', 'background'):
            print(f'TRIGGER {name} command_ms={(time.monotonic()-starts[name])*1000:.1f}', flush=True)
    adb('shell', 'run-as', APP, 'touch', 'files/' + name)


def run(tmp):
    context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
    context.load_cert_chain(tmp / 'tls.pem', tmp / 'tls.key')
    threading.Thread(target=monitor, daemon=True).start()
    for host, lane in HOSTS.items():
        cls = Server6 if ':' in host else Server
        if lane.startswith('excluded'):
            sock = socket.socket(cls.address_family, socket.SOCK_DGRAM)
            sock.bind((host, 3478))
            threading.Thread(target=observe_udp, args=(sock, lane), daemon=True).start()
        for port in ([8445, 8446] if host == PRIMARY else [8080, 8446]):
            server = cls((host, port), Fixture)
            server.ssl = context if port != 8080 else None
            threading.Thread(target=server.serve_forever, daemon=True).start()
    adb('shell', 'run-as', APP, 'mkdir', '-p', 'files')
    for n in (2, 3):
        adb('shell', '-T', f"run-as {APP} sh -c 'cat > files/{n}.conf'",
            data=(tmp / f'{n}.conf').read_bytes())
    adb('logcat', '-c')
    # Logcat is lossy during bursts. Keep it for privacy checks, not barriers.
    adb('shell', 'run-as', APP, 'mkfifo', 'files/events')
    adb('shell', 'am', 'start', '-n', ACTIVITY)
    with subprocess.Popen(['adb', 'shell', '-T', 'run-as', APP, 'cat', 'files/events'],
                          stdout=subprocess.PIPE, text=True) as log:
        try:
            for line in log.stdout:
                event = line.strip()
                if not event.startswith(('WAIT ', 'ENV ', 'PASS ', 'FEATURE ', 'DONE', 'FAIL ', 'NAV ', 'ERROR ', 'VPN ', 'STATE ')):
                    continue
                if event.startswith('STATE destroyed '):
                    step = event.split()[2]
                    if step in starts:
                        print(f'CLOSED {step} observed_ms={(time.monotonic()-starts[step])*1000:.1f}', flush=True)
                    continue
                print(event, flush=True)
                check(not event.startswith('FAIL '), 'Android probe failed')
                if event.startswith('STATE trial ') and 'native_start_ms=-1 ' in event:
                    step = event.split()[2]
                    check(trials[step] == 'busy' and 'cancel=true ' in event, 'unexpected skipped check')
                    cancelled_queue.add(step)
                if event.startswith('WAIT '):
                    with (tmp / 'marks').open('a') as f:
                        print(time.monotonic(), event.split()[1], file=f)
                    barrier(event.split()[1])
                if event == 'DONE':
                    break
            else:
                raise RuntimeError('missing device verdict')
        finally:
            log.terminate()
    for name in ('other', 'seed', 'verify', 'othercheck', 'cleared', 'otheragain', 'link', 'get', 'submit-get',
                 'post', 'submit-post', 'finish', 'onlysix', 'to-six', 'leave', 'sample', 'needsjs'):
        method = 'POST' if name in ('submit-post', 'finish') else 'GET'
        with lock:
            check(events['A', name, method] == 1 and sum(v for (_, n, _), v in events.items() if n == name) == 1,
                  'missing or replayed request: ' + name)
    records = adb('logcat', '-d')
    check(canary.encode() not in records and b'provider=OTHER' not in records, 'cookie marker in logs')
    check(all((tmp / f'client{i}.key').read_bytes().strip() not in records for i in (2, 3)), 'key in logs')
    print('PASS exact request counts, no cookie marker or private key in logcat')
    dns_report(tmp, True)
    with lock:
        check(finished == set(steps), 'missing transition')
        check(all(connections[k, lane] for k in ('A', 'B') for lane in ('4', 'trace')),
              'missing VPN path')
        check(len(probe_cost) == 3 and all(rx and tx for rx, tx in probe_cost), 'missing probe metrics')
        missing = cancelled_queue | {s for s in trials if trials[s] == 'loss'}
        check(received == costs.keys() == set(trials) - missing, 'probe accounting')
        for policy in policies:
            samples = [sum(cost) for step, cost in costs.items() if step.startswith(policy)]
            print('COST', policy, 'requests', len(samples), 'TCP bytes', sum(samples))
        check(last_tick['slow4'] - starts['slow'] > 3, 'no healthy traffic during slow probe')
        check(all(snapshot_value == (events[expected(s), 'tick/' + key, 'GET'], acked[key])
                  for s, pairs in baseline.items() for key, snapshot_value in pairs.items()), 'late stream traffic')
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
        dns_report(Path(os.environ['RUNNER_TEMP']) / 'webview-lab', False)
        raise
    finally:
        with lock:
            # Join the capture to HTTPS observations locally; do not publish source ports.
            with (Path(os.environ['RUNNER_TEMP']) / 'webview-lab/flows').open('w') as f:
                for (family, route, port), names in flows.items():
                    print(family, route, port, next(iter(names)) if len(names) == 1 else 'ambiguous', file=f)
            print('Trace counts', {k: events[k, 'trace', 'GET'] for k in ('direct', 'A', 'B')})
            print('TCP accepts', dict(connections))
            print('Direct TCP accepts by phase', dict(direct_attempts))
            print('Navigation counts', {k: v for k, v in events.items() if '/' not in k[1]})
            print('UDP to excluded destination', dict(datagrams))
            print('Streams with server timeout', sorted(timed_out))
            print('Violations', sorted(violations))
