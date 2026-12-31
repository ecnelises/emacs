import json
# SPDX-License-Identifier: GPL-3.0-or-later
"""Build the local macOS application from a statically linked editor."""
from pathlib import Path
import plistlib
import shutil
import subprocess
import sys
import tempfile
import zipfile
import runpy

exe, share, icon = map(Path, sys.argv[1:])
output = exe.parent
version = json.loads(subprocess.check_output([exe, "--version", "--json"]))
info = {
    "CFBundleIdentifier": "com.ecnelises.emacs",
    "CFBundlePackageType": "APPL",
    "CFBundleName": "Rev Emacs",
    "CFBundleDisplayName": "Rev Emacs",
    "CFBundleExecutable": exe.name,
    "CFBundleShortVersionString": version["base"],
    "CFBundleVersion": version["macBuild"],
    "CFBundleGetInfoString": version["full"],
    "CFBundleIconFile": "Emacs.icns",
    "NSHighResolutionCapable": True,
    "CFBundleDocumentTypes": [{
        "CFBundleTypeName": "Text",
        "CFBundleTypeRole": "Editor",
        "LSHandlerRank": "Alternate",
        "LSItemContentTypes": ["public.text", "public.source-code", "public.plain-text"],
    }],
}
with tempfile.TemporaryDirectory(dir=output) as tmp:
    app = Path(tmp) / (info["CFBundleName"] + ".app")
    contents = app / "Contents"
    resources = contents / "Resources"
    (contents / "MacOS").mkdir(parents=True)
    (resources / "cf").mkdir(parents=True)
    for binary in (exe, exe.with_name("emacsclient")):
        destination = contents / "MacOS" / binary.name
        shutil.copyfile(binary, destination)
        destination.chmod(0o755)
        if binary != exe:
            subprocess.run(["/usr/bin/codesign", "--force", "-s", "-", "--timestamp=none", destination],
                           check=True)
    catalog = runpy.run_path(str(icon.parent / "documents" / "catalog.py"))
    catalog["add_documents"](info, resources)
    (contents / "Info.plist").write_bytes(plistlib.dumps(info))
    shutil.copyfile(icon, resources / info["CFBundleIconFile"])
    for name in ("COPYING", "Chez-LICENSE", "Chez-NOTICE", "DAILY.md", "WORKBENCH.md", "KEYS.md",
                 "EVIL.md", "GNU-KEYS.md", "EDITOR-COMPARISON.md", "EXTENSIONS.md", "METAL.md", "WEB.md", "REMOTE.md", "REMOTE-BENCH.md", "ORG.md", "review.scm", "todo-notes.scm", "imenu-list.scm", "nxml-tools.scm", "EDITING-NOTES.md", "chez.boot",
                 "petite.boot", "org-tex.py", "org-odf.py", "ssh-file.py", "codex-socket.py", "agent-http.py", "babel-python.py", "babel-ruby.rb", "evaluate.scm", "init.scm", "gui.scm", "tty.scm", "native.scm", "mcp.scm", "attach.scm"):
        shutil.copyfile(share / name, resources / name)
    if (share / "PCRE2-LICENCE.md").is_file():
        shutil.copyfile(share / "PCRE2-LICENCE.md", resources / "PCRE2-LICENCE.md")
    for name in ("editor.fasl", "tty.fasl", "gui.fasl"):
        if (share / name).is_file():
            shutil.copyfile(share / name, resources / name)
    for lib in (Path(__file__).parent / "cf").glob("*.scm"):
        shutil.copyfile(share / "cf" / lib.name, resources / "cf" / lib.name)
    # Ad hoc signing uses no signing identity or network service.
    subprocess.run(["/usr/bin/codesign", "--force", "-s", "-", "--timestamp=none", app],
                   check=True)
    subprocess.run(["/usr/bin/codesign", "--verify", "--strict", app], check=True)
    archive = Path(tmp) / "RevEmacs.zip"
    with zipfile.ZipFile(archive, "w", zipfile.ZIP_DEFLATED) as package:
        for file in sorted(app.rglob("*")):
            if file.is_file():
                package.write(file, file.relative_to(tmp))
    destination = output / app.name
    if destination.exists():
        # Never write over a running executable in place. Restrict replacement
        # to our own build product.
        marker = destination / "Contents/Info.plist"
        if (destination.is_symlink() or not marker.is_file() or
                plistlib.loads(marker.read_bytes()).get("CFBundleIdentifier") != info["CFBundleIdentifier"]):
            raise SystemExit(f"Unrecognized application at {destination}")
        previous = Path(tmp) / "previous.app"
        destination.rename(previous)
        try:
            app.rename(destination)
        except OSError:
            previous.rename(destination)
            raise
    else:
        app.rename(destination)
    archive.replace(output / archive.name)
print(destination)
