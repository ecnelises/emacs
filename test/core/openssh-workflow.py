# SPDX-License-Identifier: GPL-3.0-or-later
"""Opt-in desktop test using the actual OpenSSH client, server and ER3 helper."""
import json
import os
import pwd
from pathlib import Path
import shutil
import shlex
import socket
import subprocess
import sys
from tempfile import TemporaryDirectory
import threading
import time


TARGET = "测试 file.txt"


def proxy(sshd, delay):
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
        try:
            while data := os.read(0, 65536):
                time.sleep(delay)
                # Drop an upload before the host receives it. The fixture
                # arms this only on an idle, established file connection.
                gate = Path("drop-before-save")
                if gate.exists():
                    gate.rename("upload-dropped")
                    client.shutdown(socket.SHUT_RDWR)
                    return
                client.sendall(data)
            client.shutdown(socket.SHUT_WR)
        except (BrokenPipeError, ConnectionResetError):
            pass  # The test may close the other direction first.

    with client, peer, subprocess.Popen(
        [sshd, "-i", "-e", "-f", "server.conf"], stdin=peer, stdout=peer
    ) as server:
        peer.close()
        threading.Thread(target=upload, daemon=True).start()
        while data := client.recv(65536):
            time.sleep(delay)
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


def client_path(path, windows):
    if not windows:
        return str(path)
    return subprocess.check_output(["wslpath", "-m", str(path)], text=True).strip()


def fixture(root, local, forced):
    windows = root != local
    # Use a private directory under the current user's home. OpenSSH
    # checks the parent directories of AuthorizedKeysFile as well.
    subprocess.run(["/usr/bin/ssh-keygen", "-q", "-t", "ed25519",
                    "-f", root / "host", "-N", ""], check=True)
    # Let the native client create its key with the required Windows
    # permissions. Only the public part crosses the filesystem boundary.
    keygen = shutil.which("ssh-keygen.exe") if windows else "/usr/bin/ssh-keygen"
    if not keygen:
        raise SystemExit("Windows OpenSSH must be on the WSL interoperability PATH")
    subprocess.run([keygen, "-q", "-t", "ed25519", "-f", client_path(local / "client", windows),
                    "-N", ""], cwd=local, check=True)
    if windows:
        shutil.copyfile(local / "client.pub", root / "client.pub")
    (local / "known").write_text("fixture " + (root / "host.pub").read_text())
    (root / "server.conf").write_text(f"""HostKey "{root}/host"
AuthorizedKeysFile "{root}/client.pub"
AuthenticationMethods publickey
PasswordAuthentication no
KbdInteractiveAuthentication no
PermitRootLogin no
PermitUserRC no
DisableForwarding yes
PermitTTY no
ForceCommand {shlex.join(map(str, forced))}
""")
    sshd = Path(os.environ.get("REV_TEST_SSHD", "/usr/sbin/sshd")).resolve(strict=True)
    delay = int(os.environ.get("REV_TEST_SSH_DELAY_MS", "40"))
    if delay < 0:
        raise ValueError("REV_TEST_SSH_DELAY_MS must be nonnegative")
    print(f"OpenSSH proxy delay per transfer in each direction: {delay} ms", flush=True)
    proxy_args = [sys.executable, str(Path(__file__).resolve()), "--proxy", str(sshd), str(delay)]
    if windows:
        # Only the client runs on Windows. The private server and project
        # stay on the Linux filesystem. No edits to either user's SSH files.
        command = subprocess.list2cmdline(
            ["wsl.exe", "-d", os.environ["WSL_DISTRO_NAME"], "--cd", str(root),
             "--exec", *proxy_args])
    else:
        command = shlex.join(proxy_args) + " 2>server.log"
    config = local / "client fixture.conf"
    config.write_text(f"""Host fixture
    User {pwd.getpwuid(os.getuid()).pw_name}
    IdentitiesOnly yes
    IdentityAgent none
    IdentityFile "{client_path(local / 'client', windows)}"
    UserKnownHostsFile "{client_path(local / 'known', windows)}"
    GlobalKnownHostsFile none
    ProxyCommand {command}
""")
    return f"(editor-ssh-config! {json.dumps(client_path(config, windows), ensure_ascii=False)})"


def workflow(root):
    from editor_pty import editor, save, undo

    helper = Path(sys.argv[4]).resolve(strict=True)
    profile = fixture(root, root, [helper, "--workspace"])
    target = root / TARGET
    original = "original 😀\n" + "正文\n" * 5000
    target.write_bytes(original.encode())
    with editor(root / "local.txt", "", profile) as (send, _):
        try:
            send(b"\x18\x06ssh+native://fixture" + str(target).encode() + b"\r",
                 b"Opened native SSH file", 10)
        except AssertionError:
            path = root / "server.log"
            if path.exists():
                print(path.read_text(errors="replace")[-1024:], file=sys.stderr)
            raise
        send("首".encode() + save, b"Saved SSH file")
        assert target.read_bytes() == ("首" + original).encode()
        send(undo + save, b"Saved SSH file")
        assert target.read_bytes() == original.encode()
        target.write_bytes(b"other writer\n")
        send(b"X" + save, b"Remote file changed")
        assert target.read_bytes() == b"other writer\n"
        send(b"\x18p=", b"Difference 1/1", 10)
        send(b"q", b"Ediff closed")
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
                    raise AssertionError(("the helper did not publish the requested bytes",
                                          expected[:80], target.read_bytes()[:80]))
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
        rescue = root / "offline.txt"
        send(b"\x18pW" + bytes(rescue) + b"\r", b"Saved local copy. SSH buffer unchanged")
        assert rescue.read_bytes() == b"!XYother writer\n"
        send(b"\x18p=", b"Difference 1/1", 10)
        send(b"q", b"Ediff closed")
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

        # The same disconnect can mean that the host never saw the edit.
        # Reconnecting, comparing and declining a reload must not replay it.
        (root / "drop-before-save").touch()
        send(b"\x01" + "未".encode() + save, b"Remote disconnected. C-x p R to verify", 10)
        assert (root / "upload-dropped").exists()
        assert target.read_bytes() == b"!XYother writer\n"
        send(b"\x18p=", b"Difference 1/1", 10)
        send(b"q", b"Ediff closed")
        send(b"\x18pR", b"Replace unsaved edits", 10)
        send(b"\x07", b"ancelled")
        assert target.read_bytes() == b"!XYother writer\n"
        send(save, b"Saved SSH file", 10)
        assert target.read_bytes() == "未!XYother writer\n".encode()
    print("OpenSSH reads, lost uploads and replies, undo, conflict and reconnect passed")


def project_command(project, helper, clangd):
    # Use only the fixture's executables and directory. Do not evaluate
    # shell text received from the SSH client.
    args = shlex.split(os.environ["SSH_ORIGINAL_COMMAND"])
    if args in (["emacs-remote", "--workspace"], ["emacs-remote", "--job"]):
        os.execv(helper, [helper, args[1]])
    if (len(args) == 9 and args[:3] == ["unset", "CDPATH;", "cd"] and
            args[3].rstrip("/") == project and
            args[4:] == ["&&", "exec", "clangd", "--background-index=false", "--enable-config=false"]):
        os.chdir(project)
        os.execv(clangd, [clangd, *args[7:]])
    raise SystemExit("Unexpected project command")


def project_workflow(root, local):
    windows = root != local
    editor, share, helper = [Path(p).resolve(strict=True) for p in sys.argv[2:5]]
    clangd = shutil.which("clangd")
    if not clangd or not shutil.which("c++"):
        raise SystemExit("The project test needs clangd and c++ on the Linux or macOS host")
    project = root / "项目 with spaces"
    project.mkdir(mode=0o700)
    main = '#include "answer.hpp"\nint main() { return answer; }\n'
    (project / "main.cpp").write_text(main)
    (project / "answer.hpp").write_text("constexpr int answer = 42;\n")
    (project / "broken.cpp").write_text("int broken = ;\n")
    forced = [sys.executable, Path(__file__).resolve(), "--project-command", project, helper, clangd]
    settings = fixture(root, local, forced)
    profile = local / "init.scm"
    profile.write_text((share / "init.scm").read_text() + "\n" + settings + """
(editor-remote-server! 'cpp "clangd" "--background-index=false" "--enable-config=false")
""")
    script = local / "check.scm"
    shutil.copyfile(Path(__file__).with_name("openssh-project.scm"), script)
    try:
        subprocess.run([editor, "--script", client_path(script, windows), client_path(share, windows),
                        client_path(profile, windows), str(project)], check=True, cwd=local, timeout=120)
    except subprocess.SubprocessError:
        log = root / "server.log"
        if log.exists():
            print(log.read_text(errors="replace")[-1024:], file=sys.stderr)
        raise
    assert (project / "main.cpp").read_text() == main
    assert (project / "answer.hpp").read_text() == "// 中文 😀\nconstexpr int answer = 42;\n"
    assert (project / "broken.cpp").read_text() == "int changed;\n"
    assert (local / "local-copy.cpp").read_bytes() == b"int mine;\n"


if __name__ == "__main__":
    if os.geteuid() == 0:
        raise SystemExit("Run the OpenSSH test as an ordinary user")
    if sys.argv[1] == "--proxy":
        proxy(sys.argv[2], int(sys.argv[3]) / 1000)
    elif sys.argv[1] == "--project-command":
        project_command(*sys.argv[2:])
    else:
        parent = Path.home() / "Library/Caches" if sys.platform == "darwin" else Path.home()
        with TemporaryDirectory(prefix=".rev-ssh-", dir=parent) as temp:
            if sys.argv[1] == "--wsl-client":
                with TemporaryDirectory(prefix="ssh-", dir=Path(sys.argv[2]).resolve().parent) as local:
                    project_workflow(Path(temp), Path(local))
            elif sys.argv[1] == "--project":
                project_workflow(Path(temp), Path(temp))
            else:
                workflow(Path(temp))
