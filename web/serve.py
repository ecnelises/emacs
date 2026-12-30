#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""Serve Rev Web on loopback. Optional desktop access is explicitly scoped."""
import argparse
import errno
import http.client
import http.server
import json
import os
from pathlib import Path
import subprocess
import urllib.parse
import uuid
import webbrowser

ROOT = Path(__file__).resolve().parents[1]
LIMIT = 1024 * 1024


class Conflict(Exception):
    pass


class Desktop:
    def __init__(self, executable, socket, paths):
        self.program = [str(executable), '--rpc-stdio', '--socket=' + socket]
        self.files = {}
        for source in paths:
            if source.is_symlink() or not source.is_file():
                raise ValueError('Expected a regular file')
            path = source.resolve(strict=True)
            if '.git' in path.parts or path.stat().st_size > LIMIT:
                raise ValueError('Choose a text file of up to 1 MiB outside Git metadata')
            self.files[uuid.uuid4().hex] = path
        if self.call('protocol/hello')['protocol'] != 'rev-emacs/1':
            raise ValueError('The editor must support rev-emacs/1')

    def call(self, name, **params):
        req = dict(jsonrpc='2.0', id=1, method=name, params=params)
        result = subprocess.run(self.program, check=True, timeout=10, capture_output=True,
                                input=(json.dumps(req, ensure_ascii=False) + '\n').encode())
        for row in result.stdout.splitlines():
            reply = json.loads(row)
            if reply.get('id') == 1 and 'result' in reply:
                return reply['result']
        raise ValueError('Editor declined the request')

    def handle(self, msg):
        action = msg['action']
        if action == 'list':
            return {'files': [{'id': i, 'name': p.name} for i, p in self.files.items()]}
        path = self.files[msg['id']]
        if path.resolve(strict=True) != path or not path.is_file() or path.stat().st_size > LIMIT:
            raise ValueError('Shared file changed')
        if action == 'head':
            # Read the tracked blob directly. No index update, hooks, filters,
            # external diff, remote access or project-supplied command.
            git = ['git', '--no-optional-locks', '-c', 'core.fsmonitor=false', '-C', str(path.parent),
                   'cat-file', 'blob', 'HEAD:./' + path.name]
            env = dict(os.environ, GIT_NO_LAZY_FETCH='1', GIT_TERMINAL_PROMPT='0')
            with subprocess.Popen(git, env=env, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL) as proc:
                data = proc.stdout.read(LIMIT + 1)
                if len(data) > LIMIT:
                    proc.kill()
                    raise ValueError('Git blob too large')
                if proc.wait(timeout=5) or b'\0' in data:
                    raise ValueError('No text blob')
            return {'text': data.decode('utf-8')}
        doc = self.call('buffer/read', path=str(path))
        if action == 'read':
            return {'text': doc['text'], 'revision': doc['revision']}
        if action != 'propose' or not isinstance(msg['text'], str):
            raise ValueError('Expected proposal')
        if msg['revision'] != doc['revision']:
            raise Conflict()
        old, new = doc['text'], msg['text']
        if old == new or '\0' in new or '\x1b' in new:
            raise ValueError('Invalid proposal')
        start, end, stop = 0, len(old), len(new)
        while start < min(end, stop) and old[start] == new[start]:
            start += 1
        while start < min(end, stop) and old[end - 1] == new[stop - 1]:
            end -= 1
            stop -= 1
        edit = dict(start=start, end=end, text=new[start:stop])
        spec = dict(path=str(path), expected_revision=doc['revision'], edits=[edit])
        return self.call('proposal/open', title='Rev Web', files=[spec])


class Handler(http.server.BaseHTTPRequestHandler):
    def send(self, status, mime, data):
        self.send_response(status)
        self.send_header('Content-Type', mime)
        self.send_header('Content-Length', str(len(data)))
        self.send_header('Cache-Control', 'no-store' if self.command == 'POST' else 'no-cache')
        self.send_header('Cross-Origin-Resource-Policy', 'same-origin')
        self.send_header('X-Rev-Editor', 'desktop' if self.server.desktop else 'standalone')
        self.send_header('X-Content-Type-Options', 'nosniff')
        self.send_header('Content-Security-Policy', "frame-ancestors 'none'")
        self.end_headers()
        if self.command != 'HEAD':
            self.wfile.write(data)

    def do_GET(self):
        if self.headers.get('Host') != self.server.address:
            return self.send_error(403)
        name = urllib.parse.urlsplit(self.path).path.removeprefix('/') or 'index.html'
        if name not in self.server.assets:
            return self.send_error(404)
        file = self.server.assets[name]
        types = {'.wasm': 'application/wasm', '.mjs': 'text/javascript', '.js': 'text/javascript',
                 '.html': 'text/html;charset=utf-8', '.css': 'text/css', '.svg': 'image/svg+xml',
                 '.webmanifest': 'application/manifest+json'}
        self.send(200, types.get(file.suffix, 'text/plain;charset=utf-8'), file.read_bytes())

    do_HEAD = do_GET

    def do_POST(self):
        if self.path != '/_rev' or not self.server.desktop:
            return self.send_error(404)
        if (self.headers.get('Host') != self.server.address or
                self.headers.get('Origin') != 'http://' + self.server.address or
                self.headers.get('X-Rev-Web') != '1' or
                self.headers.get_content_type() != 'application/json'):
            return self.send_error(403)
        try:
            n = int(self.headers['Content-Length'] or 0)
            if not 0 < n <= LIMIT * 2:
                return self.send_error(413)
            value = self.server.desktop.handle(json.loads(self.rfile.read(n)))
        except Conflict:
            return self.send_error(409)
        except (OSError, TypeError, ValueError, KeyError, subprocess.SubprocessError):
            return self.send_error(400)
        self.send(200, 'application/json', json.dumps(value, ensure_ascii=False).encode())


def make_server(root, port, desktop=None):
    names = {f.name for f in (ROOT / 'web/public').iterdir() if f.is_file()}
    names.update(['engine.wasm', 'engine.mjs', 'COPYING.txt', 'THIRD-PARTY.txt'])
    assets = {name: root / name for name in names}
    if any(not p.is_file() or p.is_symlink() for p in assets.values()):
        raise SystemExit('Build Rev Web before serving it')
    server = http.server.ThreadingHTTPServer(('127.0.0.1', port), Handler)
    server.address = '127.0.0.1:' + str(server.server_port)
    server.assets = assets
    server.desktop = desktop
    return server


def running_standalone(port):
    conn = http.client.HTTPConnection('127.0.0.1', port, timeout=2)
    try:
        conn.request('HEAD', '/')
        reply = conn.getresponse()
        return reply.status == 200 and reply.getheader('X-Rev-Editor') == 'standalone'
    except (OSError, http.client.HTTPException):
        return False
    finally:
        conn.close()


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--root', type=Path, default=ROOT / 'out/web')
    parser.add_argument('--port', type=int, default=8787)
    parser.add_argument('--open', action='store_true', help='Open the app in the default browser')
    parser.add_argument('--socket', help='Running Rev Emacs server name')
    parser.add_argument('--editor', type=Path, default=ROOT / 'out/daily/revemacs')
    parser.add_argument('--share', type=Path, action='append', help='One file for desktop review')
    args = parser.parse_args()
    if bool(args.socket) != bool(args.share):
        parser.error('Pass --socket and --share together')
    desktop = Desktop(args.editor, args.socket, args.share) if args.socket else None
    try:
        server = make_server(args.root, args.port, desktop)
    except OSError as exc:
        if exc.errno != errno.EADDRINUSE:
            raise
        if args.open and desktop is None and running_standalone(args.port):
            webbrowser.open(f'http://127.0.0.1:{args.port}/')
            raise SystemExit(0)
        parser.error('Port in use. Choose another --port or stop the previous server.')
    with server:
        url = 'http://' + server.address + '/'
        print('Rev Emacs   ' + url, flush=True)
        if args.open:
            webbrowser.open(url)
        try:
            server.serve_forever()
        except KeyboardInterrupt:
            pass
