#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""Build a self-contained Rev Web directory using Chez's em-pb target."""
import argparse
import hashlib
import json
from pathlib import Path
import shutil
import subprocess
import tempfile
import zipfile

ROOT = Path(__file__).resolve().parents[1]
WEB = ROOT / 'web'
CORE = ROOT / 'src/core'
LIBRARIES = ['json', 'budget', 'scheme-forms', 'source', 'org-outline', 'tutorial']
SOURCES = ['markers', 'regions', 'blake3', 'utf16', 'newline', 'buffer', 'snapshot']


def build(chez, output, archive=None):
    machine = chez / 'em-pb'
    boot = machine / 'boot/pb'
    if not (boot / 'libkernel.a').exists():
        raise SystemExit('Build Chez first with ./configure --emscripten --pb && make')
    if '#define VERSION "10.4.1"' not in (boot / 'scheme.h').read_text():
        raise SystemExit('Expected Chez Scheme 10.4.1')
    if not shutil.which('em++'):
        raise SystemExit('Activate the Emscripten SDK before building Rev Web')
    output.mkdir(parents=True, exist_ok=True)
    # Keep the previous deployable assets intact if the linker fails.
    with tempfile.TemporaryDirectory() as folder:
        stage = Path(folder)
        args = ['em++', '-O2', '-std=c++23', '-I', CORE, '-I', boot,
                *(CORE / (s + '.cpp') for s in SOURCES), WEB / 'engine.cpp',
                boot / 'libkernel.a', machine / 'lz4/lib/liblz4.a', '-sUSE_ZLIB=1',
                '-sMODULARIZE', '-sEXPORT_ES6', '-sEXPORT_NAME=RevEngine',
                '-sENVIRONMENT=node,worker', '-sALLOW_MEMORY_GROWTH', '-sSTACK_SIZE=2097152',
                '-sEXPORTED_FUNCTIONS=_malloc,_free', '-sEXPORTED_RUNTIME_METHODS=HEAPU8',
                '--no-entry', '-o', stage / 'engine.mjs']
        for name in ['petite.boot', 'scheme.boot']:
            args.extend(['--embed-file', f'{boot / name}@/{name}'])
        for name in ['web.scm', *(f'cf/{lib}.scm' for lib in LIBRARIES)]:
            args.extend(['--embed-file', f'{ROOT / "scheme" / name}@/{name}'])
        subprocess.run(args, check=True, cwd=ROOT)
        for file in (WEB / 'public').iterdir():
            if file.is_file() and file.name != 'sw.js':
                shutil.copyfile(file, stage / file.name)
        shutil.copyfile(ROOT / 'COPYING', stage / 'COPYING.txt')
        with (stage / 'THIRD-PARTY.txt').open('w') as notices:
            for name in ['LICENSE', 'NOTICE', 'lz4/lib/LICENSE', 'zlib/LICENSE']:
                notices.write(f'Chez Scheme 10.4.1 / {name}\n')
                notices.write((chez / name).read_text() + '\n')
        sw = WEB / 'public/sw.js'
        manifest = sorted(file.name for file in stage.iterdir())
        version = hashlib.sha256(sw.read_bytes())
        for name in manifest:
            version.update(name.encode())
            version.update((stage / name).read_bytes())
        source = sw.read_text().replace('__ASSETS__', json.dumps(manifest))
        (stage / 'sw.js').write_text(source.replace('__VERSION__', version.hexdigest()[:16]))
        for file in stage.iterdir():
            shutil.copyfile(file, output / file.name)
        if archive:
            archive.parent.mkdir(parents=True, exist_ok=True)
            with zipfile.ZipFile(archive, 'w', compression=zipfile.ZIP_DEFLATED) as out:
                for file in sorted(stage.iterdir()):
                    out.write(file, file.name)
    print('Rev Web built in', output)


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--chez', type=Path, required=True, help='ChezScheme 10.4.1 source tree')
    parser.add_argument('--output', type=Path, default=ROOT / 'out/web')
    parser.add_argument('--archive', type=Path, help='Also create a static site ZIP')
    opts = parser.parse_args()
    build(opts.chez.resolve(), opts.output.resolve(), opts.archive)
