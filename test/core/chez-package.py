# SPDX-License-Identifier: GPL-3.0-or-later
"""Build without lisp/ or an Emacs binary, relocate and exercise the result."""
import os
from pathlib import Path
import plistlib
from shutil import copy2, copytree
from subprocess import run
import sys
from tempfile import TemporaryDirectory

root = Path(__file__).resolve().parents[2]
cmake, chez = sys.argv[1:3]
embedded = "--embedded" in sys.argv[3:]
with TemporaryDirectory(prefix="Chez standalone ") as tmp:
    home = Path(tmp)
    source = home / "source"
    build = home / "build"
    for name in ("VERSION", "cmake/Version.cmake", "cmake/rev-version.h.in", "CMakeLists.txt", "COPYING", "cmake/TTYEmoji.cmake", "cmake/ChezEditor.cmake",
                 "src/nsmetal.m", "src/nsmetal.h", "src/nsglyphatlas.m", "src/nsglyphatlas.h",
                 "src/nsglyphmasks.inc",
                 "src/nsframescene.mm", "scheme/METAL.md", "scheme/REMOTE.md", "scheme/REMOTE-BENCH.md", "scheme/ORG.md",
                 "lib-src/emacs-remote.cpp", "lib-src/rev-emacsclient.cpp", "lib-src/hexl.c",
                 "scheme/chez", "scheme/compile.scm", "scheme/chez-edit", "scheme/package.py",
                 "scheme/bundle.py", "nextstep/Cocoa/RevEmacs.icns",
                 "etc/revemacs.desktop",
                 "scheme/PCRE2-LICENCE.md", "scheme/DAILY.md", "scheme/WORKBENCH.md", "scheme/KEYS.md",
                 "scheme/WEB.md", "scheme/TREE-SITTER-LICENSE",
                 "scheme/EVIL.md", "scheme/GNU-KEYS.md", "scheme/EDITOR-COMPARISON.md",
                 "scheme/EXTENSIONS.md", "scheme/review.scm", "scheme/todo-notes.scm", "scheme/imenu-list.scm", "scheme/nxml-tools.scm", "scheme/EDITING-NOTES.md", "scheme/org-tex.py", "scheme/org-odf.py", "scheme/ssh-file.py", "scheme/codex-socket.py", "scheme/agent-http.py", "scheme/babel-python.py", "scheme/babel-ruby.rb", "scheme/evaluate.scm", "scheme/init.scm", "scheme/native.scm", "scheme/mcp.scm", "scheme/attach.scm",
                 "scheme/gui.scm", "scheme/desktop-gui.scm", "scheme/tty.scm"):
        (source / name).parent.mkdir(parents=True, exist_ok=True)
        copy2(root / name, source / name)
    for name in ("scheme/cf", "src/core", "nextstep/Cocoa/documents", "etc/images/icons/hicolor"):
        copytree(root / name, source / name)
    for header in (root / "lib-src").glob("remote-*.h"):
        copy2(header, source / "lib-src" / header.name)
    data = Path("admin/unidata")
    (source / data).mkdir(parents=True)
    for path in (root / data).glob("emoji*.txt"):
        copy2(path, source / data)
    assert not list(source.rglob("*.el"))
    notices = ["-DEMACS_CHEZ_NOTICES=" + sys.argv[4]] if embedded and len(sys.argv) > 4 else []
    run([cmake, "-S", source, "-B", build, "-DBUILD_TESTING=OFF",
         "-DCMAKE_BUILD_TYPE=Release", "-DEMACS_CHEZ_EXECUTABLE=" + chez, *notices], check=True)
    target = "daily-editor" if embedded else "package-chez-editor"
    run([cmake, "--build", build, "--target", target, "-j4"], check=True)
    if embedded:
        # The default macOS build creates the bundle. An unchanged rebuild
        # reuses the signature and archive, and a missing app is rebuilt.
        application = build / "Rev Emacs.app"
        archive = build / "RevEmacs.zip"
        assert application.is_dir() and archive.is_file()
        with_pcre = (build / "share/chez-emacs/PCRE2-LICENCE.md").is_file()
        before = archive.stat().st_mtime_ns
        run([cmake, "--build", build, "--target", "package-emacs"], check=True)
        assert archive.stat().st_mtime_ns == before
        application.rename(home / "first build.app")
        run([cmake, "--build", build, "--target", target], check=True)
        assert (application / "Contents/MacOS/revemacs").is_file()
        run([cmake, "--install", build, "--prefix", home / "install"], check=True)
        (home / "install").rename(home / "moved prefix")
        run(["/usr/bin/ditto", "-x", "-k", archive, home], check=True)
        bundle = home / "Rev Emacs.app"
        info = plistlib.loads((bundle / "Contents/Info.plist").read_bytes())
        assert info["CFBundleExecutable"] == "revemacs"
        assert info["CFBundleIdentifier"] == "com.ecnelises.emacs"
        assert info["CFBundleName"] == info["CFBundleDisplayName"] == "Rev Emacs"
        assert (bundle / "Contents/Resources" / info["CFBundleIconFile"]).read_bytes() == (
            source / "nextstep/Cocoa/RevEmacs.icns").read_bytes()
        resources = bundle / "Contents/Resources"
        assert (resources / "Seti-LICENSE.txt").is_file()
        documents = info["CFBundleDocumentTypes"]
        assert documents[-1]["LSItemContentTypes"] == ["public.text", "public.source-code", "public.plain-text"]
        types = {}
        for item in documents[:-1]:
            assert item["LSHandlerRank"] == "Alternate" and item["CFBundleTypeRole"] == "Editor"
            data = (resources / item["CFBundleTypeIconFile"]).read_bytes()
            assert data[:4] == b"icns" and int.from_bytes(data[4:8], "big") == len(data)
            offset, sizes = 8, set()
            while offset < len(data):
                size = int.from_bytes(data[offset+4:offset+8], "big")
                assert size > 8 and data[offset+8:offset+12] == b"\x89PNG"
                sizes.add(data[offset:offset+4])
                offset += size
            assert offset == len(data) and {b"icp4", b"icp5", b"ic07", b"ic10"} <= sizes
            for identifier in item["LSItemContentTypes"]:
                assert identifier not in types
                types[identifier] = item["CFBundleTypeIconFile"]
        assert types["public.c-source"] != types["public.c-plus-plus-source"]
        assert "com.microsoft.typescript" in types and "public.mpeg-2-transport-stream" not in types
        assert "com.apple.binary-property-list" not in types
        for declaration in info["UTImportedTypeDeclarations"]:
            assert types[declaration["UTTypeIdentifier"]] == declaration["UTTypeIconFile"]
        assert not list(build.rglob("*.so"))
        assert not any(f.suffix in {".el", ".elc", ".pdmp", ".so"} or f.name == "chez"
                       for f in bundle.rglob("*"))
        run(["/usr/bin/codesign", "--verify", "--strict", bundle], check=True)
        run([cmake, "--build", build, "--target", "clean"], check=True)
        assert not archive.exists() and not application.exists()
    else:
        run([cmake, "-E", "tar", "xzf", build / "ChezEditor.tar.gz"], cwd=home, check=True)
    source.rename(home / "unavailable-source")
    build.rename(home / "unavailable-build")
    if embedded:
        binary = bundle / "Contents/MacOS/revemacs"
        expected = {p.name for p in (root / "scheme/cf").glob("*.scm")}
        for location in (bundle / "Contents/Resources", home / "moved prefix/share/chez-emacs"):
            for name in ("WORKBENCH.md", "KEYS.md", "EVIL.md", "GNU-KEYS.md", "EDITOR-COMPARISON.md",
                         "EXTENSIONS.md", "REMOTE.md", "REMOTE-BENCH.md", "ORG.md", "METAL.md", "review.scm", "todo-notes.scm", "imenu-list.scm", "nxml-tools.scm", "org-tex.py", "org-odf.py", "ssh-file.py", "codex-socket.py", "agent-http.py", "babel-python.py", "babel-ruby.rb", "evaluate.scm", "native.scm", "mcp.scm", "attach.scm", "tty.scm", "gui.scm", "init.scm"):
                assert (location / name).is_file()
            if with_pcre:
                assert (location / "PCRE2-LICENCE.md").read_bytes() == (root / "scheme/PCRE2-LICENCE.md").read_bytes()
            assert not any(p.suffix in (".sls", ".ss") for p in location.rglob("*"))
            assert {p.name for p in (location / "cf").glob("*.scm")} == expected
            for name in ("editor.fasl", "tty.fasl", "gui.fasl"):
                assert (location / name).is_file()
        for client in (bundle / "Contents/MacOS/emacsclient", home / "moved prefix/bin/emacsclient"):
            assert b"Rev Emacs client" in run([client, "--version"], capture_output=True, check=True).stdout
        host = [binary, "--batch"]
        tty = ["--embedded", binary, bundle / "Contents/Resources"]
    else:
        package = home / "ChezEditor"
        host = [package / "chez-edit", "native"]
        tty = ["--package", package]
    env = dict(HOME=tmp, PATH="/usr/bin:/bin", LC_ALL="en_US.UTF-8")
    if embedded:
        cli = home / "moved prefix/bin/revemacs"
        result = run([cli, "-Q", "--batch"], env=env, cwd=home, check=True,
                     input=b'(insert-text "installed")\n(show)\n(quit)\n', capture_output=True)
        assert b'"installed"' in result.stdout, result
    result = run(host, env=env, cwd=home, check=True,
                 input=b'(insert-text "relocated")\n(show)\n(quit)\n', capture_output=True)
    assert b'"relocated"' in result.stdout, result
    if embedded:
        for name in ("extensions", "scopes", "packages", "completion", "consult", "dabbrev", "kmacro",
                     "structure", "special", "navigation", "display", "org", "org-lifecycle",
                     "org-capture", "buffers", "editing", "evil"):
            run([sys.executable, root / f"test/core/{name}-workflow.py", *tty],
                cwd=home, env=env, check=True)
    run([sys.executable, root / "test/core/chez-tty.py", *tty],
        cwd=home, env=env, check=True)
