# SPDX-License-Identifier: GPL-3.0-or-later
"""Build without lisp/ or an Emacs binary, relocate and exercise the result."""
import os
from pathlib import Path
from shutil import copy2, copytree
from subprocess import run
import sys
from tempfile import TemporaryDirectory

root = Path(__file__).resolve().parents[2]
cmake, chez = sys.argv[1:]
with TemporaryDirectory(prefix="Chez standalone ") as tmp:
    home = Path(tmp)
    source = home / "source"
    build = home / "build"
    for name in ("CMakeLists.txt", "COPYING", "cmake/TTYEmoji.cmake", "cmake/ChezEditor.cmake",
                 "lib-src/emacs-remote.cpp", "lib-src/hexl.c",
                 "tools/chez/chez", "tools/chez/chez-edit", "tools/chez/package.py",
                 "tools/chez/DAILY.md", "tools/chez/init.ss", "tools/chez/native.ss",
                 "tools/chez/gui.ss", "tools/chez/tty.ss"):
        (source / name).parent.mkdir(parents=True, exist_ok=True)
        copy2(root / name, source / name)
    for name in ("tools/chez/cf", "src/core"):
        copytree(root / name, source / name)
    data = Path("admin/unidata")
    (source / data).mkdir(parents=True)
    for path in (root / data).glob("emoji*.txt"):
        copy2(path, source / data)
    assert not list(source.rglob("*.el"))
    run([cmake, "-S", source, "-B", build, "-DBUILD_TESTING=OFF",
         "-DCMAKE_BUILD_TYPE=Release", "-DEMACS_CHEZ_EXECUTABLE=" + chez], check=True)
    run([cmake, "--build", build, "--target", "package-chez-editor", "-j4"], check=True)
    run([cmake, "-E", "tar", "xzf", build / "ChezEditor.tar.gz"], cwd=home, check=True)
    source.rename(home / "unavailable-source")
    build.rename(home / "unavailable-build")
    package = home / "ChezEditor"
    env = dict(HOME=tmp, PATH="/usr/bin:/bin", LC_ALL="en_US.UTF-8")
    result = run([package / "chez-edit", "native"], env=env, cwd=home, check=True,
                 input=b'(insert-text "relocated")\n(show)\n(quit)\n', capture_output=True)
    assert b'"relocated"' in result.stdout, result
    run([sys.executable, root / "test/core/chez-tty.py", "--package", package],
        cwd=home, env=env, check=True)
