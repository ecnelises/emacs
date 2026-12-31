# SPDX-License-Identifier: GPL-3.0-or-later
"""Bundle the local macOS Chez distribution and standalone editor."""
from pathlib import Path
import sys
import tarfile
import tempfile

source = Path(__file__).resolve().parent
chez, text, cocoa, output = map(Path, sys.argv[1:])
runtime = chez.resolve().parent
prefix = runtime.parents[2]  # lib/csvVERSION/MACHINE
files = {
    "chez": source / "chez",
    "chez-edit": source / "chez-edit",
    "WORKBENCH.md": source / "WORKBENCH.md",
    "DAILY.md": source / "DAILY.md",
    "EXTENSIONS.md": source / "EXTENSIONS.md",
    "ORG.md": source / "ORG.md",
    "REMOTE-BENCH.md": source / "REMOTE-BENCH.md",
    "REMOTE.md": source / "REMOTE.md",
    "METAL.md": source / "METAL.md",
    "WEB.md": source / "WEB.md",
    "KEYS.md": source / "KEYS.md",
    "EVIL.md": source / "EVIL.md",
    "GNU-KEYS.md": source / "GNU-KEYS.md",
    "EDITOR-COMPARISON.md": source / "EDITOR-COMPARISON.md",
    "EDITING-NOTES.md": source / "EDITING-NOTES.md",
    "COPYING": source.parent / "COPYING",
    "lib/libchez_text.so": text,
    "lib/libchez_cocoa.so": cocoa,
    "runtime/LICENSE": prefix / "LICENSE",
    "runtime/NOTICE": prefix / "NOTICE",
}
for name in ("chez", "petite.boot", "chez.boot"):
    files["runtime/" + name] = runtime / name
for name in ("review.scm", "todo-notes.scm", "imenu-list.scm", "nxml-tools.scm", "org-tex.py", "org-odf.py", "ssh-file.py", "codex-socket.py", "agent-http.py", "babel-python.py", "babel-ruby.rb", "evaluate.scm", "init.scm", "native.scm", "mcp.scm", "attach.scm", "gui.scm", "tty.scm"):
    files["scheme/" + name] = source / name
for module in sorted((source / "cf").glob("*.scm")):
    files["scheme/cf/" + module.name] = module


def metadata(info):
    info.uid = info.gid = 0
    info.uname = info.gname = ""
    return info


with tempfile.TemporaryDirectory(dir=output.parent) as tmp:
    archive = Path(tmp) / output.name
    with tarfile.open(archive, "w:gz", dereference=True) as bundle:
        for name, path in files.items():
            if not path.is_file():
                raise SystemExit(f"Missing required package file {path}")
            bundle.add(path, "ChezEditor/" + name, filter=metadata)
    archive.replace(output)
print(output)
