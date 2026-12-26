# SPDX-License-Identifier: GPL-3.0-or-later
"""Opt-in macOS test using the actual OpenSSH client, server and ER3 helper."""
import os
from pathlib import Path
import shlex
import socket
import subprocess
import sys
from tempfile import TemporaryDirectory
import threading
import time


TARGET = "测试 file.txt"


def proxy():
    # macOS session setup needs a peer address. Only give sshd the
    # connected socket, after closing the transient loopback listener.
    with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as listener:
        listener.bind(("127.0.0.1", 0))
        listener.listen(1)
        client = socket.create_connection(listener.getsockname())
        peer, addr = listener.accept()
        if addr != client.getsockname():
            raise RuntimeError("Unexpected loopback peer")

    def upload():
        while data := os.read(0, 65536):
            client.sendall(data)
        client.shutdown(socket.SHUT_WR)

    with client, peer, subprocess.Popen(
        ["/usr/sbin/sshd", "-i", "-e", "-f", "server.conf"], stdin=peer, stdout=peer
    ) as server:
        peer.close()
        threading.Thread(target=upload, daemon=True).start()
        while data := client.recv(65536):
            # Interrupt only the reply. Check the *real helper's* committed
            # bytes before breaking the local SSH connection. Never inspect
            # or change anything in the SSH protocol stream.
            gate = Path("drop-after-save")
            if gate.exists() and Path(TARGET).read_bytes() == gate.read_bytes():
                gate.rename("reply-held")
                deadline = time.monotonic() + 5
                while not Path("release").exists() and time.monotonic() < deadline:
                    time.sleep(0.01)
                client.shutdown(socket.SHUT_RDWR)
                break
            sys.stdout.buffer.write(data)
            sys.stdout.buffer.flush()
        server.wait(timeout=3)


def workflow(root):
    from editor_pty import editor, save, undo

    helper = Path(sys.argv[4]).resolve(strict=True)
    # Use a private directory under the current user's home. OpenSSH
    # checks the parent directories of AuthorizedKeysFile as well.
    for name in ("host", "client"):
        subprocess.run(["/usr/bin/ssh-keygen", "-q", "-t", "ed25519",
                        "-f", root / name, "-N", ""], check=True)
    (root / "known").write_text("fixture " + (root / "host.pub").read_text())
    (root / "server.conf").write_text(f"""HostKey "{root}/host"
AuthorizedKeysFile "{root}/client.pub"
AuthenticationMethods publickey
PasswordAuthentication no
KbdInteractiveAuthentication no
PermitRootLogin no
PermitUserRC no
DisableForwarding yes
PermitTTY no
ForceCommand {shlex.quote(str(helper))} --workspace
""")
    command = shlex.join([sys.executable, str(Path(__file__).resolve()), "--proxy"])
    (root / "client.conf").write_text(f"""Host fixture
    IdentitiesOnly yes
    IdentityAgent none
    IdentityFile "{root}/client"
    UserKnownHostsFile "{root}/known"
    GlobalKnownHostsFile /dev/null
    ProxyCommand {command} 2>server.log
""")
    wrapper = root / "ssh"
    wrapper.write_text('#!/bin/sh\nexec /usr/bin/ssh -F client.conf "$@" 2>client.log\n')
    wrapper.chmod(0o700)
    target = root / TARGET
    original = "original 😀\n" + "正文\n" * 5000
    target.write_bytes(original.encode())
    with editor(root / "local.txt", "", PATH=f"{root}:/usr/bin:/bin") as (send, _):
        send(b"\x18\x06ssh+native://fixture" + str(target).encode() + b"\r",
             b"Opened native SSH file", 10)
        send("首".encode() + save, b"Saved SSH file")
        assert target.read_bytes() == ("首" + original).encode()
        send(undo + save, b"Saved SSH file")
        assert target.read_bytes() == original.encode()
        target.write_bytes(b"other writer\n")
        send(b"X" + save, b"Remote file changed")
        assert target.read_bytes() == b"other writer\n"
        send(b"\x18pR", b"Replace unsaved edits")
        send(b"yes\r", b"Reverted remote buffer")
        send(b"\x01!" + save, b"Saved SSH file")
        assert target.read_bytes() == b"!other writer\n"

        def lose_reply(key, expected, more=None):
            (root / "drop-after-save").write_bytes(expected)
            send(key + save, b"Remote save running")
            deadline = time.monotonic() + 5
            while not (root / "reply-held").exists():
                if time.monotonic() > deadline:
                    raise AssertionError("the helper did not publish the requested bytes")
                time.sleep(0.01)
            try:
                if more:
                    send(*more)
            finally:
                (root / "release").touch()
            send(b"", b"Remote disconnected. C-x p R to verify", 10)
            assert target.read_bytes() == expected
            (root / "reply-held").unlink()
            (root / "release").unlink()

        # Type during a delayed acknowledgement, then break the transport.
        lose_reply(b"X", b"!Xother writer\n", (b"Y", b"!XYother"))
        send(b"\x18pR", b"Remote save verified. Newer edits pending", 10)
        assert target.read_bytes() == b"!Xother writer\n"
        send(save, b"Saved SSH file")
        assert target.read_bytes() == b"!XYother writer\n"

        # Undoing to the previous save point cannot certify the server's
        # contents. Reading the server must not replay the undone Z.
        lose_reply(b"Z", b"!XYZother writer\n")
        send(undo, b"!XYother writer")
        send(b"\x03z:", b"Eval Scheme")
        send(b"(document-dirty? (current-document))\r", b"=> #t")
        send(b"\x18pR", b"Remote save verified. Newer edits pending", 10)
        assert target.read_bytes() == b"!XYZother writer\n"
        send(save, b"Saved SSH file")
        assert target.read_bytes() == b"!XYother writer\n"
    print("Local OpenSSH, paged read, guarded saves, lost replies, undo, conflict and reconnect passed")


if __name__ == "__main__":
    if os.geteuid() == 0:
        raise SystemExit("Run the OpenSSH test as an ordinary user")
    if sys.argv[1:] == ["--proxy"]:
        proxy()
    else:
        with TemporaryDirectory(prefix="chez-ssh-", dir=Path.home() / "Library/Caches") as temp:
            workflow(Path(temp))
