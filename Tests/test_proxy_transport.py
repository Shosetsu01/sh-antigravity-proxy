import json
import os
import plistlib
import selectors
import shutil
import socket
import subprocess
import sys
import tempfile
import threading
from contextlib import ExitStack
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from socketserver import StreamRequestHandler, ThreadingTCPServer

from ssh_fixture import check_ssh_session


PROBE = Path(__file__).resolve().parents[1] / '.build.noindex' / 'ProxyTransportTests'
TRAFFIC_HOST = 'payload.example.invalid'
TRAFFIC_BODY = b'R' * 131_091
TRAFFIC_REPLY = b'HTTP/1.1 200 OK\r\nContent-Length: 131091\r\nConnection: close\r\n\r\n' + TRAFFIC_BODY


def check_local_socks(reply: bytes, expected: int) -> None:
    with socket.socket() as listener:
        listener.bind(('127.0.0.1', 0))
        listener.listen(1)
        listener.settimeout(4)
        port = listener.getsockname()[1]
        subprocess.run([PROBE, 'owns', str(port), str(os.getpid())], check=True, timeout=4)
        greetings: list[bytes] = []

        def serve() -> None:
            client, _ = listener.accept()
            with client:
                client.settimeout(2)
                greetings.append(client.recv(3, socket.MSG_WAITALL))
                client.sendall(reply)

        thread = threading.Thread(target=serve, daemon=True)
        thread.start()
        result = subprocess.run([PROBE, 'socks', str(port)], timeout=5)
        thread.join(timeout=4)
        assert result.returncode == expected, result.returncode
        assert greetings == [b'\x05\x01\x00'], greetings


def main() -> None:
    subprocess.run([PROBE], check=True, timeout=5)
    check_local_socks(b'\x05\x00', 0)
    check_local_socks(b'\x05\xff', 1)
    check_local_socks(b'\x05', 1)
    print('Local SOCKS5 handshake cases passed')
    check_routes_and_session()
    if '--layout' in sys.argv:
        subprocess.run([PROBE, 'layout-checks'], check=True, timeout=35)


def check_router(upstream: str, http_port: int, via_proxy: list[str]) -> None:
    # Drop both NO_PROXY variables, as a child tool can do. This exercises the SOCKS router itself.
    relay = subprocess.Popen([PROBE, 'routing-fixture', upstream, '*.work.example'],
                             stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True)
    def line():
        with selectors.DefaultSelector() as ready:
            ready.register(relay.stdout, selectors.EVENT_READ)
            assert ready.select(timeout=12), 'routing fixture timed out'
        return relay.stdout.readline().strip()

    def toggle(command):
        relay.stdin.write(command + '\n')
        relay.stdin.flush()
        assert line() == 'OK'

    def traffic():
        relay.stdin.write('traffic\n')
        relay.stdin.flush()
        return tuple(map(int, line().split()))

    try:
        port = int(line())
        def fetch(host):
            return subprocess.run(['/usr/bin/curl', '-q', '-s', '--max-time', '3', f'http://{host}:{http_port}/'],
                                  env={'http_proxy': f'socks5h://127.0.0.1:{port}'}, capture_output=True, timeout=5)

        assert b'LOCAL-ROUTE-OK' in fetch('localhost').stdout
        assert fetch('unlisted-through-relay.example').returncode != 0
        assert 'unlisted-through-relay.example' in via_proxy
        with socket.create_connection(('127.0.0.1', port), timeout=3) as conn:
            conn.sendall(b'\x05\x01\x00')
            assert conn.recv(2, socket.MSG_WAITALL) == b'\x05\x00'
            conn.sendall(b'\x05\x01\x00\x01\x7f\x00\x00\x01' + http_port.to_bytes(2, 'big'))
            assert conn.recv(10, socket.MSG_WAITALL)[:2] == b'\x05\x00'
            toggle('disable')
            try:
                assert conn.recv(1) == b''
            except ConnectionResetError:
                pass
        assert fetch('localhost').returncode != 0
        toggle('enable')
        assert b'LOCAL-ROUTE-OK' in fetch('localhost').stdout
        assert traffic() == (0, 0), 'Direct requests, failed CONNECT and negotiation count as traffic'
        upload = b'GET / HTTP/1.1\r\nX-Padding: ' + b'U' * 65_573 + b'\r\n\r\n'
        host = TRAFFIC_HOST.encode('ascii')
        for n in (1, 2):
            with socket.create_connection(('127.0.0.1', port), timeout=4) as conn:
                conn.sendall(b'\x05\x02\x00\x01')
                assert conn.recv(2, socket.MSG_WAITALL) == b'\x05\x00'
                conn.sendall(b'\x05\x01\x00\x03' + bytes([len(host)]) + host + b'\x00\x50')
                assert conn.recv(10, socket.MSG_WAITALL)[:2] == b'\x05\x00'
                conn.sendall(upload)
                conn.shutdown(socket.SHUT_WR)
                assert conn.recv(len(TRAFFIC_REPLY), socket.MSG_WAITALL) == TRAFFIC_REPLY
                assert not conn.recv(1)
            assert traffic() == (n * len(upload), n * len(TRAFFIC_REPLY))
        assert subprocess.run([PROBE, 'health', upstream], timeout=8).returncode == 1
        assert 'connectivitycheck.gstatic.com' in via_proxy
        assert traffic() == (2 * len(upload), 2 * len(TRAFFIC_REPLY))
        # gRPC-Go sends CONNECT to the proxy port. No real DNS, credentials or audio.
        with socket.create_connection(('127.0.0.1', port), timeout=4) as conn:
            conn.sendall(b'CO')
            conn.sendall(b'NNECT ' + host + b':443 HTTP/1.1\r\nHost: ' + host + b':443\r\n\r\n')
            ok = b'HTTP/1.1 200 Connection Established\r\n\r\n'
            assert conn.recv(len(ok), socket.MSG_WAITALL) == ok
            conn.sendall(upload)
            assert conn.recv(len(TRAFFIC_REPLY), socket.MSG_WAITALL) == TRAFFIC_REPLY
        assert via_proxy[-1] == TRAFFIC_HOST
        relay.stdin.write('stats\n')
        relay.stdin.flush()
        assert line() == '3 3 0', 'Only successful routes should count'
        for target in [b'aicode.googleapis.com:443', b'bad@host:443', b'localhost:22']:
            before = len(via_proxy)
            with socket.create_connection(('127.0.0.1', port), timeout=4) as conn:
                conn.sendall(b'CONNECT ' + target + b' HTTP/1.1\r\n\r\n')
                assert conn.recv(12, socket.MSG_WAITALL).startswith(b'HTTP/1.1 5')
            assert via_proxy[before:] == (['aicode.googleapis.com'] if target.startswith(b'aicode') else [])
    finally:
        relay.stdin.close()
        try:
            relay.wait(timeout=5)
        except subprocess.TimeoutExpired:
            relay.kill()
            relay.wait()
        relay.stdout.close()
    assert relay.returncode == 0


def check_routes_and_session() -> None:
    via_proxy: list[str] = []
    direct: list[str] = []
    health_payload = threading.Event()

    class Socks(StreamRequestHandler):
        def handle(self):
            self.request.settimeout(4)
            header = self.rfile.read(2)
            if len(header) != 2 or header[0] != 5 or 0 not in self.rfile.read(header[1]):
                return
            self.wfile.write(b'\x05\x00')
            if self.rfile.read(4) != b'\x05\x01\x00\x03':
                return
            size = self.rfile.read(1)
            if size:
                host = self.rfile.read(size[0]).decode('ascii')
                via_proxy.append(host)
                self.rfile.read(2)
                if host == 'connectivitycheck.gstatic.com':
                    self.wfile.write(b'\x05\x00\x00\x01' + bytes(6))
                    if self.rfile.read(1) == b'\x16':  # TLS handshake from the launcher's health probe.
                        health_payload.set()
                    return
                if host == TRAFFIC_HOST:
                    self.wfile.write(b'\x05\x00\x00\x01' + bytes(6))
                    while self.rfile.readline(131_072) not in (b'\r\n', b''):
                        pass
                    self.wfile.write(TRAFFIC_REPLY)
                    return
                self.wfile.write(b'\x05\x02\x00\x01' + bytes(6))

    class Origin(BaseHTTPRequestHandler):
        def handle(self):
            try:
                super().handle()
            except ConnectionResetError:
                # Disabling the router deliberately resets the still-open test connection.
                pass

        def do_GET(self):
            direct.append(self.headers['Host'].split(':')[0])
            body = b'<html><body>LOCAL-ROUTE-OK</body></html>'
            self.send_response(200)
            self.send_header('Content-Length', str(len(body)))
            self.end_headers()
            self.wfile.write(body)

        def log_message(self, *_args): pass

    with ExitStack() as stack:
        socks = stack.enter_context(ThreadingTCPServer(('127.0.0.1', 0), Socks))
        socks.daemon_threads = True
        origin = stack.enter_context(ThreadingHTTPServer(('127.0.0.1', 0), Origin))
        for server in (socks, origin):
            threading.Thread(target=server.serve_forever, daemon=True).start()
            stack.callback(server.shutdown)
        port = str(socks.server_address[1])
        http_port = origin.server_address[1]
        zones = '*.work.example'
        hosts = ('work.example', 'a.b.work.example', 'notwork.example', 'work.example.evil.test')
        env = json.loads(subprocess.check_output([PROBE, 'client-environment', port, zones], text=True))
        for host in hosts:
            url = f'http://{host}:{http_port}/'
            result = subprocess.run(
                ['/bin/sh', '-c', 'exec "$@"', 'sh', '/usr/bin/curl', '-q', '-s', '--max-time', '3',
                 '--resolve', f'{host}:{http_port}:127.0.0.1', url],
                env=env, capture_output=True, timeout=5,
            )
            allowed = host in hosts[:2]
            assert (b'LOCAL-ROUTE-OK' in result.stdout) == allowed, host
            assert (host in direct) == allowed and (host in via_proxy) != allowed, host
        check_router(port, http_port, via_proxy)
        assert health_payload.is_set(), 'The health check never exchanged TLS data with the upstream'

        if '--chromium' in sys.argv:
            direct.clear()
            via_proxy.clear()
            chrome = '/Applications/Google Chrome.app/Contents/MacOS/Google Chrome'
            args = subprocess.check_output([PROBE, 'client-arguments', port, zones], text=True).splitlines()
            # Use loopback for all fixture DNS records, so a DIRECT fallback would hit the origin.
            real_args = args
            args = [a for a in real_args if not a.startswith('--host-resolver-rules=')]
            mapping = ', '.join(f'MAP {host} 127.0.0.1' for host in hosts)
            mapped_args = [*args, f'--host-resolver-rules={mapping}, MAP * ~NOTFOUND, EXCLUDE 127.0.0.1']
            cases = [(host, mapped_args) for host in hosts] + [('unlisted.example', real_args)]
            for host, flags in cases:
                with tempfile.TemporaryDirectory() as profile:
                    result = subprocess.run(
                        [chrome, '--headless', '--dump-dom', '--use-mock-keychain', '--no-first-run',
                         '--disable-sync', '--disable-background-networking', '--disable-component-update',
                         f'--user-data-dir={profile}', *flags, f'http://{host}:{http_port}/'],
                        capture_output=True, timeout=25, check=True,
                    )
                    allowed = host in hosts[:2]
                    assert (b'LOCAL-ROUTE-OK' in result.stdout) == allowed, host
                    assert (host in direct) == allowed and (host in via_proxy) != allowed, host
            print('Chromium: zone, nested subdomain and two similar external domains passed')
        with tempfile.TemporaryDirectory() as folder:
            app = Path(folder) / 'Fixture.app'
            fixture = app / 'Contents' / 'MacOS' / 'Fixture'
            fixture.parent.mkdir(parents=True)
            shutil.copy2(PROBE, fixture)
            (app / 'Contents' / 'Info.plist').write_bytes(plistlib.dumps({
                'CFBundleExecutable': 'Fixture', 'CFBundleIdentifier': 'org.example.antigravity-proxy-test',
                'CFBundlePackageType': 'APPL', 'LSUIElement': True,
            }))
            subprocess.run(['/usr/bin/codesign', '--force', '--sign', '-', app], check=True, capture_output=True)
            test_env = {**os.environ, 'LAUNCHER_TEST_PORT': port, 'LAUNCHER_TEST_DIR': folder,
                        'LAUNCHER_TEST_APP': str(fixture), 'LAUNCHER_TEST_BUNDLE': str(app)}
            subprocess.run([PROBE, 'session-checks'], check=True, timeout=40, env=test_env)
            if '--ssh' in sys.argv:
                check_ssh_session(PROBE, test_env)
        print('Shell/curl inherited routes and SOCKS failure beyond the local listener passed')

if __name__ == '__main__':
    main()
