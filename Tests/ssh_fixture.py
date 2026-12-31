from contextlib import contextmanager
import os
import pwd
import socket
import subprocess
import tempfile
import time
from pathlib import Path


@contextmanager
def local_server(alias: str, test_env: dict[str, str]):
    with tempfile.TemporaryDirectory() as folder:
        root = Path(folder)
        for key in ('host_key', 'client_key'):
            subprocess.run(['/usr/bin/ssh-keygen', '-q', '-t', 'ed25519', '-N', '', '-f', root / key], check=True)
        with socket.socket() as available:
            available.bind(('127.0.0.1', 0))
            port = available.getsockname()[1]
        user = pwd.getpwuid(os.getuid()).pw_name
        (root / 'known_hosts').write_text(f'[127.0.0.1]:{port} ' + (root / 'host_key.pub').read_text())
        (root / 'sshd_config').write_text(
            f'ListenAddress 127.0.0.1\nPort {port}\nHostKey "{root / "host_key"}"\n'
            f'AuthorizedKeysFile "{root / "client_key.pub"}"\nPidFile "{root / "sshd.pid"}"\n'
            f'AllowUsers {user}\nPermitOpen 127.0.0.1:{test_env["LAUNCHER_TEST_PORT"]}\n'
            'AllowTcpForwarding local\nPasswordAuthentication no\nKbdInteractiveAuthentication no\n'
            'UsePAM no\nStrictModes no\nPermitTTY no\n'
        )
        (root / 'ssh_config').write_text(
            f'Host {alias}\n HostName 127.0.0.1\n Port {port}\n User {user}\n'
            f' IdentityFile "{root / "client_key"}"\n UserKnownHostsFile "{root / "known_hosts"}"\n'
            ' GlobalKnownHostsFile /dev/null\n IdentitiesOnly yes\n'
        )
        with subprocess.Popen(['/usr/sbin/sshd', '-D', '-e', '-f', root / 'sshd_config'],
                              stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.PIPE) as server:
            try:
                deadline = time.monotonic() + 4
                while True:
                    if server.poll() is not None:
                        raise RuntimeError(server.stderr.read().decode(errors='replace'))
                    try:
                        with socket.create_connection(('127.0.0.1', port), timeout=1):
                            break
                    except ConnectionRefusedError:
                        if time.monotonic() >= deadline:
                            raise
                        time.sleep(0.05)
                yield (root / 'ssh_config').read_text()
            finally:
                if server.poll() is None:
                    server.terminate()
                server.wait(timeout=5)


def check_ssh_session(probe: Path, test_env: dict[str, str]) -> None:
    with tempfile.TemporaryDirectory() as folder, local_server("loopback-test", test_env) as first, \
            local_server("loopback-secondary", test_env) as second:
        (Path(folder) / "ssh_config").write_text(first + second)
        subprocess.run([probe, 'ssh-session-checks'], check=True, timeout=50,
                       env={**test_env, 'LAUNCHER_TEST_DIR': folder})
