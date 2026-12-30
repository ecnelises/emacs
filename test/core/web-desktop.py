#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""Check Chrome -> local bridge -> real -nw proposal review in a temporary repo."""
import argparse
import fcntl
import http.client
import os
from pathlib import Path
import pty
import select
import struct
import subprocess
import sys
import tempfile
import termios
import time

from playwright.sync_api import expect, sync_playwright

root = Path(__file__).resolve().parents[2]
parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument('--chrome')
parser.add_argument('--editor', type=Path, default=root / 'out/daily/revemacs')
args = parser.parse_args()
editor = args.editor.resolve()


def wait(master, marker):
    end = time.monotonic() + 10
    data = b''
    while marker not in data:
        if not select.select([master], [], [], max(0, end - time.monotonic()))[0]:
            raise AssertionError((marker, data[-300:]))
        chunk = os.read(master, 65536)
        assert chunk
        data += chunk


def exercise(master, env, name, path):
    cmd = [sys.executable, root / 'web/serve.py', '--port', '0', '--editor', editor,
           '--socket', name, '--share', path]
    with subprocess.Popen(cmd, stdout=subprocess.PIPE, env=env, text=True) as server:
        try:
            url = server.stdout.readline().strip().split()[-1]
            conn = http.client.HTTPConnection(url.split('/')[2], timeout=5)
            conn.request('POST', '/_rev', b'{"action":"list"}')
            assert conn.getresponse().status == 403
            conn.close()
            with sync_playwright() as pw:
                browser = pw.chromium.launch(executable_path=args.chrome)
                page = browser.new_page()
                page.on('dialog', lambda dialog: dialog.accept())
                page.goto(url)
                expect(page.locator('#runtime')).to_contain_text('10.4.1', timeout=20000)
                area = page.locator('.active textarea')

                def command(cmd):
                    page.keyboard.press('Alt+x')
                    page.locator('#answer').fill(cmd)
                    page.keyboard.press('Enter')

                command('connect-editor')
                expect(page.locator('#label')).to_have_text('Desktop file')
                page.keyboard.press('Enter')
                expect(area).to_have_value('正文😀\n')
                command('git-show-head')
                expect(area).to_have_value('base\n')
                command('other-window')
                area.fill('正文😀更新\n')
                command('propose-edits')
                expect(page.locator('#notice')).to_contain_text('Proposal sent')
                wait(master, b'Review proposal')
                assert path.read_text() == '正文😀\n'
                os.write(master, b'\x03\x03')
                wait(master, b'Applied 1/1')
                os.write(master, b'\x18\x13')
                wait(master, b'Saved')
                assert path.read_text() == '正文😀更新\n'
                command('propose-edits')
                expect(page.locator('#notice')).to_contain_text('Desktop buffer changed')
                browser.close()
                print('Desktop transport, Git HEAD, review, save and stale proposal rejection passed')
        finally:
            server.terminate()


with tempfile.TemporaryDirectory() as folder:
    tmp = Path(folder).resolve()
    path = tmp / 'note.org'
    name = f'web-test-{os.getpid()}'
    env = dict(os.environ, TERM='xterm-256color', LC_ALL='en_US.UTF-8', HOME=str(tmp),
               XDG_CONFIG_HOME=str(tmp), CHEZ_EDITOR_STATE='off', REV_EMACS_SOCKET_NAME=name,
               GIT_CONFIG_NOSYSTEM='1', GIT_CONFIG_GLOBAL=os.devnull)
    path.write_text('base\n')
    for cmd in [['init', '-q'], ['add', 'note.org'],
                ['-c', 'user.name=Test', '-c', 'user.email=test@example.invalid', 'commit', '-qm', 'Base']]:
        subprocess.run(['git', *cmd], check=True, cwd=tmp, env=env)
    path.write_text('正文😀\n')
    master, slave = pty.openpty()
    try:
        fcntl.ioctl(master, termios.TIOCSWINSZ, struct.pack('HHHH', 26, 120, 0, 0))
        with subprocess.Popen([editor, '-nw', f'--server={name}', '-Q', path], env=env,
                              cwd=tmp, stdin=slave, stdout=slave, stderr=slave) as process:
            try:
                wait(master, b'Server listening')
                exercise(master, env, name, path)
            finally:
                process.terminate()
    finally:
        os.close(master)
        os.close(slave)
