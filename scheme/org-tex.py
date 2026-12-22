# SPDX-License-Identifier: GPL-3.0-or-later
"""Run the fixed TeX pipeline for editor-generated input in a fresh directory."""
from pathlib import Path
import os
import shutil
import struct
import subprocess
import sys
from tempfile import TemporaryDirectory


def main(mode):
    # Visit-time projections never launch this helper. The caller emits
    # markup from a closed vocabulary, with no user TeX preamble or input.
    maximum = 16 << 20
    source = sys.stdin.buffer.read((4 << 20) + 1)
    if len(source) > (4 << 20) or mode not in ("pdf", "math"):
        raise ValueError("invalid TeX request")
    search = os.pathsep.join(dict.fromkeys(
        [p for p in os.get_exec_path() if os.path.isabs(p)] +
        ["/opt/homebrew/bin", "/Library/TeX/texbin", "/usr/local/bin", "/usr/bin", "/bin"]))
    with TemporaryDirectory(prefix="rev-org-tex-") as tmp:
        root = Path(tmp)
        env = dict(PATH=search, HOME=tmp, TMPDIR=tmp, TMP=tmp, TEMP=tmp,
                   XDG_CACHE_HOME=tmp, TEXMFHOME=tmp, TEXMFCONFIG=tmp, TEXMFVAR=tmp,
                   openin_any="p", openout_any="p", shell_escape="f", LC_ALL="C")
        (root / "document.tex").write_bytes(source)

        def run(name, *args):
            exe = shutil.which(name, path=search)
            if not exe:
                raise ValueError(name + " is not installed")
            result = subprocess.run([exe, *args], cwd=root, env=env, timeout=35,
                                    stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL,
                                    stderr=subprocess.DEVNULL)
            if result.returncode:
                log = root / "document.log"
                message = ""
                if log.is_file():
                    with log.open("r", errors="replace") as stream:
                        message = next((s[2:].strip() for s in stream if s.startswith("! ")), "")
                raise ValueError((name + " failed. " + message)[:160])

        def read(name):
            path = root / name
            if not 0 < path.stat().st_size <= maximum:
                raise ValueError("invalid output size")
            return path.read_bytes()

        args = ("-no-shell-escape", "-interaction=nonstopmode", "-halt-on-error", "document.tex")
        if mode == "pdf":
            run("xelatex", *args)
            run("xelatex", *args)
            data = read("document.pdf")
            if not data.startswith(b"%PDF-"):
                raise ValueError("missing PDF")
            return data
        run("latex", *args)
        run("dvipng", "-D", "280", "-T", "tight", "-bg", "Transparent", "-nogs", "-norawps",
            "-o", "page-%d.png", "document.dvi")
        out = bytearray(b"ORG1")
        for index in range(1, 33):
            name = f"page-{index}.png"
            if not (root / name).is_file():
                break
            page = read(name)
            if len(out) + len(page) + 4 > maximum:
                raise ValueError("preview images too large")
            out.extend(struct.pack("!I", len(page)))
            out.extend(page)
        return out


if __name__ == "__main__":
    try:
        response = main(sys.argv[1])
    except (ValueError, OSError, subprocess.TimeoutExpired) as error:
        response = ("ERROR " + " ".join(str(error).split())[:180]).encode()
    sys.stdout.buffer.write(response)
