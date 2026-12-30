"""Exercise the helpers of a locally built, signed .app using only loopback."""
import base64
import hashlib
import json
import os
from pathlib import Path
import select
import socket
import ssl
import struct
import subprocess
import sys
import tempfile
import time

ENV = dict(PATH='/usr/bin:/bin', LC_ALL='C', HYSTERIA_DISABLE_UPDATE_CHECK='true')


def free_port(kind=socket.SOCK_STREAM):
    with socket.socket(type=kind) as sock:
        sock.bind(('127.0.0.1', 0))
        return sock.getsockname()[1]


def receive(stream, count):
    assert select.select([stream], [], [], 10)[0], 'Supervisor timeout'
    result = stream.read(count)
    assert len(result) == count, 'Supervisor terminated unexpectedly'
    return result


def check_client(bundle, kind, config, listen):
    command = [bundle / 'MacOS/AntigravityProxy', '--supervise-transport', kind]
    with subprocess.Popen(command, stdin=subprocess.PIPE, stdout=subprocess.PIPE, env=ENV) as proc:
        try:
            payload = json.dumps(config).encode()
            proc.stdin.write(struct.pack('H', len(payload)) + payload)
            proc.stdin.flush()
            assert struct.unpack('i', receive(proc.stdout, 4))[0] > 1
            for _ in range(60):
                try:
                    with socket.create_connection(('127.0.0.1', listen), timeout=2) as client:
                        client.sendall(bytes([5, 1, 0]))
                        assert client.recv(2, socket.MSG_WAITALL) == bytes([5, 0])
                        break
                except ConnectionRefusedError:
                    if proc.poll() is not None:
                        raise
                    time.sleep(0.12)
            else:
                raise TimeoutError('No SOCKS5 listener')
            proc.stdin.write(bytes([1]))
            proc.stdin.flush()
            assert receive(proc.stdout, 1) == bytes([1])
        finally:
            proc.stdin.close()
            proc.wait(timeout=6)
        assert proc.returncode == 0
    with socket.socket() as test:
        assert test.connect_ex(('127.0.0.1', listen)) != 0
    print(kind, 'SOCKS5 and shutdown OK')


def check_hysteria(bundle, directory):
    cert = directory / 'cert.pem'
    key = directory / 'key.pem'
    subprocess.run(['/usr/bin/openssl', 'req', '-x509', '-newkey', 'ec', '-pkeyopt',
                    'ec_paramgen_curve:prime256v1', '-pkeyopt', 'ec_param_enc:named_curve',
                    '-nodes', '-days', '1', '-subj', '/CN=Test', '-keyout', key, '-out', cert],
                   check=True, stderr=subprocess.DEVNULL)
    pin = hashlib.sha256(ssl.PEM_cert_to_DER_cert(cert.read_text())).hexdigest()
    address = f'127.0.0.1:{free_port(socket.SOCK_DGRAM)}'
    secret = os.urandom(18).hex()
    settings = directory / 'config.json'
    settings.write_text(json.dumps(dict(listen=address, tls=dict(cert=str(cert), key=str(key)),
                                       auth=dict(type='password', password=secret), disableUDP=True)))
    command = [bundle / 'Helpers/hysteria', 'server', '-c', settings]
    with subprocess.Popen(command, env=ENV) as server:
        try:
            time.sleep(0.5)
            assert server.poll() is None
            listen = free_port()
            check_client(bundle, 'hysteria', dict(server=address, auth=secret,
                         tls=dict(insecure=True, pinSHA256=pin),
                         socks5=dict(listen=f'127.0.0.1:{listen}', disableUDP=True)), listen)
        finally:
            server.terminate()
            server.wait(timeout=5)


if __name__ == '__main__':
    app = Path(sys.argv[1]).resolve(strict=True)
    subprocess.run(['/usr/bin/codesign', '--verify', '--deep', '--strict', app], check=True)
    contents = app / 'Contents'
    port = free_port()
    check_client(contents, 'shadowsocks', dict(server='127.0.0.1', server_port=free_port(),
                 method='2022-blake3-aes-128-gcm', password=base64.b64encode(os.urandom(16)).decode(),
                 local_address='127.0.0.1', local_port=port, mode='tcp_only'), port)
    with tempfile.TemporaryDirectory() as folder:
        check_hysteria(contents, Path(folder))
