# SPDX-License-Identifier: GPL-3.0-or-later
"""Compiler columns after multi-byte source, through a live editor and build job."""
import os
from pathlib import Path
import re
import shutil
import subprocess
from tempfile import TemporaryDirectory

from editor_pty import editor, undo


def exercise(root, name, code, command, profile="", rebuild=True, failure=1, **env):
    with editor(root / name, code, profile, TMPDIR=str(root), **env) as (send, check):
        send(b"\x18pc" + command.encode() + b"\r", f"compile exited {failure}".encode(), 30)
        send(b"\x18pn", (f'File "{name}", line ' if name.endswith(".ml") else name + ":").encode())
        send(b"\x03z:", b"Eval Scheme")
        send(b"(point)\r", f"=> {code.index('missing')}".encode())
        check(b"\x04" * len("missing") + b"42", code.replace("missing", "42"))
        if rebuild:
            send(b"\x18pc\r", b"compile exited 0", 30)


def run_saved(path, code, mode, failure, marker, profile=""):
    result = mode + (b"-build exited " if mode == b"scribble" else b"-run exited ")
    with editor(path, code, profile) as (send, check):
        send(b"!\x03\x0b", b"Save or reconcile")
        send(undo + b"\x03\x0b", b"Type yes")
        send(b"no\r", b"Cancelled")
        send(b"\x18pe", b"Type yes")
        send(b"yes\r", result + failure, 30)
        send(b"\x18pn", marker)
        send(b"\x03z:", b"Eval Scheme")
        send(b"(point)\r", f"=> {code.index('missing')}".encode())
        check(b"\x04" * len("missing") + b"42", code.replace("missing", "42"))
        if not profile:
            send(b"\x03\x0b", b"Type yes")
            send(b"yes\r", result + b"0", 30)
        if mode == b"racket":
            send(b"\x03\x14", b"Test saved ")
            send(b"yes\r", b"racket-test exited 0", 30)


def directory_jobs(root):
    # A jump to the project root instead of the compiler's working
    # directory must not silently edit a different file with the same name.
    out = root / "out 目录"
    out.mkdir()
    shadow = root / "local.cpp"
    shadow.write_text("unchanged\n123456\n")
    code = "one\n  missing\n"
    if shutil.which("make", path="/usr/bin:/bin"):
        (out / "Makefile").write_text("all:\n\t@echo 'local.cpp:2:3: error: test'\n")
        exercise(out, "local.cpp", code, 'make -C "out 目录"', rebuild=False, failure=0)
        if shutil.which("c++", path="/usr/bin:/bin"):
            (out / "Makefile").write_text("all:\n\t@c++ -fsyntax-only ../main.cpp\n")
            exercise(root, "main.cpp", "int main() {\n  return missing;\n}\n",
                     'make -C "out 目录"', failure=2)
    # A CMake toolchain outside the system prefix may bring its own
    # shared libraries. Carry only that search path into the PTY.
    libs = {k: os.environ[k] for k in ("LD_LIBRARY_PATH", "DYLD_LIBRARY_PATH") if k in os.environ}
    ninja = shutil.which("ninja")
    if ninja:
        (out / "build.ninja").write_text(
            "rule compile\n  command = echo 'local.cpp:2:3: error: test'\n"
            "  description = testing\nbuild all: compile\n")
        exercise(out, "local.cpp", code, f'"{ninja}" -C "out 目录"', rebuild=False, failure=0, **libs)
        cmake = shutil.which("cmake")
        if cmake:
            (root / "CMakeLists.txt").write_text(
                'cmake_minimum_required(VERSION 3.15)\nproject(test NONE)\n'
                'add_custom_target(check ALL COMMAND "${CMAKE_COMMAND}" -E echo '
                '"local.cpp:2:3: error: test" COMMENT "testing" VERBATIM)\n')
            subprocess.run([cmake, "-G", "Ninja", "-S", root, "-B", root / "obj 目录",
                            "-DCMAKE_MAKE_PROGRAM=" + ninja], check=True)
            exercise(root / "obj 目录", "local.cpp", code,
                     f'"{cmake}" --build "obj 目录"', rebuild=False, failure=0, **libs)
    assert shadow.read_text() == "unchanged\n123456\n"


def parallel_make(root):
    make = shutil.which("make", path="/usr/bin:/bin")
    if not make or b"GNU Make" not in subprocess.run(
            [make, "--version"], capture_output=True).stdout:
        return
    # Both recursive jobs must have entered before either diagnostic.
    # No sleep-based assumption about which one prints its header first.
    left, right = root / "left", root / "right"
    left.mkdir()
    right.mkdir()
    (root / "parallel.mk").write_text(
        ".PHONY: all left right\nall: left right\nleft right:\n\t@$(MAKE) -C $@\n")
    wait = ("i=0; while [ ! -f {} ]; do i=$$((i + 1)); "
            "[ $$i -lt 250 ] || exit 2; sleep .02; done")
    (left / "Makefile").write_text(
        "all:\n\t@" + wait.format("../right/ready") + "\n"
        "\t@echo 'unique.c:2:3: error: unique'\n"
        "\t@echo 'shared.c:2:3: error: ambiguous'\n\t@touch finished\n")
    (right / "Makefile").write_text(
        "all:\n\t@touch ready\n\t@" + wait.format("../left/finished") + "\n")
    code = "one\n  missing\n"
    (left / "unique.c").write_text(code)
    (left / "shared.c").write_text("untouched\n  other\n")
    (right / "shared.c").write_text(code)
    (root / "shared.c").write_text("root\n  untouched\n")
    with editor(root / "test.c", "", LC_ALL="C") as (send, check):
        send(b"\x18pcmake -j2 -w -f parallel.mk\r", b"compile exited 0", 15)
        send(b"\x18pn", b"unique.c:2:3: error: unique")
        send(b"\x1b:(point)\r", b"=> 6")
        send(b"\x18pn", b"Source file (parallel Make)")
        send(b"\x07", b"Cancelled")
        # The log remembers the diagnostic row, even after cancellation.
        send(b"\x18pO\r", b"Source file (parallel Make)")
        send(b"right\r", b"shared.c:2:3: error: ambiguous")
        check(b"!", code.replace("missing", "!missing"), right / "shared.c")
        assert (left / "shared.c").read_text() == "untouched\n  other\n"
        assert (root / "shared.c").read_text() == "root\n  untouched\n"
        send(b"\x18pP", b"unique.c:2:3: error: unique")
    print("Interleaved GNU Make diagnostics, disambiguation and reverse navigation passed")


def mixed_make_ninja(root):
    make = shutil.which("make", path="/usr/bin:/bin")
    ninja = shutil.which("ninja")
    if not make or not ninja or b"GNU Make" not in subprocess.run(
            [make, "--version"], capture_output=True).stdout:
        return
    libs = {k: os.environ[k] for k in ("LD_LIBRARY_PATH", "DYLD_LIBRARY_PATH") if k in os.environ}
    work = root / "nested"
    obj = work / "obj 目录"
    obj.mkdir(parents=True)
    (root / "mixed.mk").write_text(
        "all:\n\t@$(MAKE) -C nested\n\t@echo 'top.c:2:3: warning: parent'\n")
    (work / "Makefile").write_text(f'all:\n\t@"{ninja}" -C "obj 目录"\n')
    (root / "top.c").write_text("top\n  parent\n")
    code = "one\n  missing\n"
    for shadow in (work, root):
        (shadow / "leaf.c").write_text("shadow\n  untouched\n")
    for noise in ("awk 'BEGIN {for(i=0;i<1200;i++)print i}'", "head -c 300000 /dev/zero && echo"):
        (obj / "build.ninja").write_text(
            f"rule output\n  command = {noise} && echo 'leaf.c:2:3: error: nested'\n"
            "  description = nested test\nbuild all: output\n")
        with editor(obj / "leaf.c", code, LC_ALL="C", **libs) as (send, check):
            send(b"\x18pcmake -w -f mixed.mk\r", b"compile exited 0 (truncated)", 15)
            send(b"\x18pn", b"leaf.c:2:3: error: nested")
            send(b"\x1b:(point)\r", b"=> 6")
            send(b"\x18pn", b"top.c:2:3: warning: parent")
            send(b"\x1b:(point)\r", b"=> 6")
            send(b"\x18pP", b"leaf.c:2:3: error: nested")
            check(b"!", "one\n  !missing\n")
        for shadow in (work, root):
            assert (shadow / "leaf.c").read_text() == "shadow\n  untouched\n"
    print("Recursive Make and Ninja diagnostics survived line and byte limits")


def parallel_drivers(root):
    make, cmake, ninja = (shutil.which(tool) for tool in ("make", "cmake", "ninja"))
    if not all((make, cmake, ninja)) or b"GNU Make" not in subprocess.run(
            [make, "--version"], capture_output=True).stdout:
        return
    # The left Ninja reports its diagnostic after CMake has started
    # another build in the right subtree. Keep both Make children alive.
    left, right = root / "direct", root / "generated"
    obj, build = left / "obj", right / "out debug"
    obj.mkdir(parents=True)
    right.mkdir()
    (root / "drivers.mk").write_text(
        ".PHONY: all direct generated\nall: direct generated\ndirect generated:\n\t@$(MAKE) -C $@\n")
    wait = ("i=0; while [ ! -f {} ]; do i=$$((i + 1)); "
            "[ $$i -lt 300 ] || exit 2; sleep .02; done")
    (left / "Makefile").write_text(f'all:\n\t@"{ninja}" -C obj\n')
    (obj / "build.ninja").write_text(
        "rule driver\n  command = touch started && " + wait.format("../../generated/ready") +
        " && echo 'early.c:2:3: error: direct' && touch finished\nbuild all: driver\n")
    (right / "Makefile").write_text(
        "all:\n\t@" + wait.format("../direct/obj/started") +
        f'\n\t"{cmake}" --build "out debug"\n\t@touch ready\n\t@' +
        wait.format("../direct/obj/finished") + "\n")
    (right / "CMakeLists.txt").write_text(
        'cmake_minimum_required(VERSION 3.15)\nproject(drivers NONE)\n'
        'add_custom_target(report ALL COMMAND "${CMAKE_COMMAND}" -E echo '
        '"late.c:2:3: error: generated" VERBATIM)\n')
    subprocess.run([cmake, "-G", "Ninja", "-S", right, "-B", build,
                    "-DCMAKE_MAKE_PROGRAM=" + ninja], check=True)
    code = "one\n  missing\n"
    (obj / "early.c").write_text(code)
    (build / "late.c").write_text(code)
    libs = {k: os.environ[k] for k in ("LD_LIBRARY_PATH", "DYLD_LIBRARY_PATH") if k in os.environ}
    with editor(root / "test.c", "", LC_ALL="C", **libs) as (send, check):
        send(b"\x18pcmake -j2 -w -f drivers.mk\r", b"compile exited 0", 20)
        send(b"\x18pn", b"late.c:2:3: error: generated")
        send(b"\x18pn", b"early.c:2:3: error: direct")
        send(b"\x18pP", b"late.c:2:3: error: generated")
        check(b"!", "one\n  !missing\n", build / "late.c")
    print("Parallel Make with interleaved Ninja and CMake builds passed")


def marker_jobs(root):
    code = "int i;\nint j;\nint k;\n"
    error, warning = b"\x1b[31m!", b"\x1b[33m?"
    with editor(root / "lines.cpp", code,
                "(import (cf extensions)) (mode-default! 'cpp 'display-line-numbers 'relative)") as (send, check):
        command = (b"echo 'lines.cpp:2:3: error: problem'; "
                   b"echo 'lines.cpp:3: warning: careful'; exit 1")
        frame = send(b"\x18pc" + command + b"\r", b"compile exited 1")
        assert error + b"1 " in frame and warning + b"2 " in frame, frame[-1200:]
        frame = send(b"x", b"1:2")
        assert error not in frame and warning not in frame, frame[-800:]
        plain = re.sub(rb"\x1b\[[0-9;]*m", b"", frame)
        assert b" 1 int j;" in plain and b" 2 int k;" in plain, plain[-800:]
        frame = send(undo, b"1:1")
        assert error + b"1 " in frame and warning + b"2 " in frame, frame[-800:]
        frame = send(b"\x18pctrue\r", b"compile exited 0")
        assert error not in frame and warning not in frame, frame[-800:]
        plain = re.sub(rb"\x1b\[[0-9;]*m", b"", frame)
        assert b" 1 int j;" in plain and b" 2 int k;" in plain, plain[-800:]


with TemporaryDirectory() as tmp:
    root = Path(tmp)
    (root / ".chez-project").touch()
    directory_jobs(root)
    parallel_make(root)
    mixed_make_ninja(root)
    parallel_drivers(root)
    marker_jobs(root)
    # The same line from tools reporting four different column conventions.
    for unit, column in (("auto", 4), ("utf-8", 9), ("utf-16", 5), ("display", 13)):
        exercise(root, "a.cpp", "a\n\t你😀missing\n",
                 f"echo 'a.cpp:2:{column}: problem'; exit 1",
                 f"(import (cf extensions)) (mode-default! 'cpp 'compilation-column-unit '{unit})",
                 rebuild=False)
    ml = "let x =\n  (* 你😀 *) missing\n"
    start = len(ml.splitlines()[1].split("missing")[0].encode())
    exercise(root, "space name.ml", ml,
             f"""echo 'File "space name.ml", line 2, characters {start}-{start + 7}:'; exit 1""",
             "(import (cf extensions)) (mode-default! 'ocaml 'compilation-column-unit 'utf-8)",
             rebuild=False)
    if shutil.which("ocamlc", path="/usr/bin:/bin"):
        exercise(root, "main.ml", ml, "ocamlc -c main.ml", failure=2)
        print("OCaml next-error, edit and rebuild passed")
    if shutil.which("ocaml", path="/usr/bin:/bin"):
        run_saved(root / "file name.ml", ml, b"ocaml", b"2", b'file name.ml", line 2')
    racket = '#lang racket/base\n\t(displayln (list "你😀" missing))\n(module+ test (void))\n'
    profile = ""
    if not all(shutil.which(tool, path="/usr/bin:/bin") for tool in ("racket", "raco")):
        # A deterministic port location even on systems without Racket.
        profile = """(editor-runner! 'racket 'run "/bin/sh" "-c"
                      "echo 'file name.rkt:2:30: unbound'; exit 1")
                     (editor-runner! 'racket 'test "/bin/sh" "-c" "exit 0")"""
    run_saved(root / "file name.rkt", racket, b"racket", b"1", b"file name.rkt:2:30", profile)
    docs = root / "manual"
    docs.mkdir()
    guide = docs / "指南 demo.scrbl"
    source = '#lang scribble/manual\n@title{手册}\n\t@(number->string missing)\n'
    profile = ""
    if not os.environ.get("EMACS_TEST_SCRIBBLE"):
        profile = """(editor-runner! 'scribble 'run "/bin/sh" "-c"
                      "echo 'manual/指南 demo.scrbl:3:25: missing: unbound'; exit 1")"""
    run_saved(guide, source, b"scribble", b"1", "指南 demo.scrbl:3:25".encode(), profile)
    if not profile:
        generated = docs / (guide.name + ".out") / "指南 demo.html"
        assert b"42" in generated.read_bytes()
        assert not (root / "scribble.css").exists()
        print("Scribble next-error, edit and HTML build passed")
    if shutil.which("clang++", path="/usr/bin:/bin"):
        exercise(root, "main.cpp", "int main() {\n  /* 你😀 */ return missing;\n}\n",
                 "clang++ -fsyntax-only main.cpp")
        print("Clang++ next-error, edit and rebuild passed")
    if os.environ.get("EMACS_TEST_SWIFT"):
        exercise(root, "main.swift", "func demo() -> Int { /* 你😀 */ return missing }\n",
                 "swiftc -typecheck -module-cache-path .cache main.swift")
        print("Swift next-error, edit and rebuild passed")
    if shutil.which("ruby", path="/usr/bin:/bin"):
        code = "def square(x)\n  x * x # 你😀\n)\nend\n"
        with editor(root / "main.rb", code) as (send, check):
            send(b"\x18pcruby -c main.rb\r", b"compile exited 1")
            send(b"\x18pn", b"main.rb:3:")
            check(b"\x04", code.replace("\n)\n", "\n\n"))
            send(b"\x18pc\r", b"compile exited 0")
            check(undo, code)
        print("Ruby syntax check, next-error, save, recheck and undo passed")
print("Compiler column conversions passed")
