# SPDX-License-Identifier: GPL-3.0-or-later
"""Never stage a different file or reset a different index entry from a stale review."""
import os
from pathlib import Path
import shutil
import subprocess
from tempfile import TemporaryDirectory

from editor_pty import editor


def mx(cmd):
    return b"\x1bx" + cmd.encode() + b"\r"


with TemporaryDirectory(prefix="rev-git-review-") as tmp:
    home = Path(tmp).resolve()
    root = home / "work"
    root.mkdir()
    isolated = dict(GIT_CONFIG_GLOBAL=os.devnull, GIT_CONFIG_NOSYSTEM="1", GIT_TERMINAL_PROMPT="0",
                    PATH="/usr/bin:/bin:/opt/homebrew/bin", LC_ALL="C")
    if not shutil.which("git", path=isolated["PATH"]):
        print("Git unavailable")
        raise SystemExit

    def git(*args):
        return subprocess.check_output(["git", *args], env=dict(HOME=str(home), **isolated), cwd=root)

    git("init", "-q", "-b", "main")
    git("config", "core.hooksPath", os.devnull)
    git("config", "user.name", "Tester")
    git("config", "user.email", "test@example.invalid")
    path = root / "real file.txt"
    path.write_text("base\n")
    git("add", "--", path.name)
    git("commit", "-qm", "base")

    def rewrite(value, stage=False):
        status = git("status", "--porcelain")
        before = path.stat()
        path.write_text(value + "\n")
        if stage:
            git("add", "--", path.name)
            assert index() == (value + "\n").encode()
        else:
            os.utime(path, ns=(before.st_atime_ns, before.st_mtime_ns))
        assert git("status", "--porcelain") == status

    def index():
        return git("show", ":" + path.name)

    with editor(path, "seen\n", **isolated) as (send, check):
        send(b"\x18g", b"Unstaged changes")
        rewrite("new!")
        send(b"s", b"File changed")
        assert index() == b"base\n"
        send(b"gs", b"Type yes")
        rewrite("late")
        send(b"yes\r", b"File changed")
        assert index() == b"base\n"
        send(b"gsyes\r", b"Staged file")
        assert index() == b"late\n"
        for key, value in ((b"u", "edit"), (b"c", "next")):
            rewrite(value, stage=True)
            send(key, b"Git state changed")
            assert index() == (value + "\n").encode()
            send(b"q", b"Cancelled")
            send(b"\x18g", b"Staged changes")
        send(b"gu", b"Type yes")
        rewrite("more", stage=True)
        send(b"yes\r", b"Git state changed")
        assert index() == b"more\n"
        send(b"guyes\r", b"Unstaged file")
        assert index() == b"base\n"
        send(b"q", b"Cancelled")
        send(b"\x03greal\r", b"Git actions")
        rewrite("last")
        send(b"stage file\r", b"File changed")
        assert index() == b"base\n"
        # A partially staged file can change only in the index, with
        # both the worktree and the two displayed "M" flags unchanged.
        git("add", "--", path.name)
        path.write_text("live\n")
        send(b"\x18g", b"Unstaged changes")
        path.write_text("side\n")
        git("add", "--", path.name)
        path.write_text("live\n")
        assert git("status", "--porcelain").startswith(b"MM ")
        send(b"s", b"Git state changed")
        assert index() == b"side\n" and path.read_text() == "live\n"
        send(b"q", b"Cancelled")
    print("Same-status worktree and index races, refresh, confirmation and partial staging passed")

    # One merge exercises both a short diff3 conflict and a modify/delete.
    attributes = root / ".gitattributes"
    override = root / ".git" / "info" / "attributes"
    attributes.write_text("*.txt conflict-marker-size=3\n*.note conflict-marker-size=10\n")
    removed = root / "z-deleted.txt"
    for file in (path, removed):
        file.write_text("base\n")
    git("add", "--", path.name, attributes.name, removed.name)
    git("commit", "-qm", "common")
    git("config", "merge.conflictStyle", "diff3")
    git("switch", "-qc", "topic")
    path.write_text("theirs\n")
    removed.unlink()
    git("commit", "-qam", "theirs")
    git("switch", "-q", "main")
    for file in (path, removed):
        file.write_text("mine\n")
    git("commit", "-qam", "ours")
    try:
        git("merge", "--no-edit", "topic")
    except subprocess.CalledProcessError as error:
        assert error.returncode == 1
    conflict = path.read_text()
    assert conflict.startswith("<<< HEAD\nmine\n||| ") and "\nbase\n===\ntheirs\n>>> topic\n" in conflict
    unmerged = git("ls-files", "-u", "-z")
    assert unmerged.count(b"\0") == 5
    resolve = mx("git-mark-resolved")
    with editor(path, conflict, **isolated) as (send, check):
        send(resolve, b"Resolve remaining conflict markers")
        send(b"\x18g", b"0 staged    2 conflicts")
        send(b"", b"both modified")
        send(b"", b"deleted by them")
        send(b"s", b"Resolve remaining conflict markers")
        send(b"q", b"Cancelled")
        assert git("ls-files", "-u", "-z") == unmerged
        check(mx("smerge-keep-base"), "base\n")
        check(b"\x18u", conflict)
        check(mx("smerge-keep-lower"), "theirs\n")
        send(resolve, b"Type yes")
        override.write_text("*.txt conflict-marker-size=9\n")
        send(b"yes\r", b"Conflict marker setting changed")
        assert git("ls-files", "-u", "-z") == unmerged
        override.unlink()
        # Replacing a single unmerged stage keeps both porcelain and
        # the cached raw diff identical. The stage list must still match.
        send(resolve, b"Type yes")
        status = git("status", "--porcelain")
        oid = git("rev-parse", "HEAD:" + path.name).strip()
        subprocess.run(["git", "update-index", "-z", "--index-info"], cwd=root, check=True,
                       input=b"100644 " + oid + b" 3\t" + path.name.encode() + b"\0",
                       env=dict(HOME=str(home), **isolated))
        assert git("status", "--porcelain") == status
        send(b"yes\r", b"Git state changed")
        assert git("ls-files", "-u", "-z").count(b"\0") == 5
        send(b"\x18g", b"Unmerged")
        send(b"syes\r", b"Staged resolution")
        assert index() == b"theirs\n"
        send(b"q", b"Cancelled")
    assert git("status", "--porcelain", "--", removed.name).startswith(b"UD ")
    with editor(removed, "mine\n", **isolated) as (send, check):
        send(resolve + b"yes\r", b"Staged resolution")
        assert not git("ls-files", "-u")
        assert git("show", ":" + removed.name) == b"mine\n"
    example = "<<<<<<< A\ntext\n=======\nexample\n>>>>>>> B\n"
    wide = "<<<<<<<<<< HEAD\n" + example + "==========\nother\n>>>>>>>>>> topic\n"
    with editor(root / "example.note", wide, **isolated) as (send, check):
        check(mx("smerge-keep-upper"), example)
    print("Custom merge markers, diff3 sides, attribute and unmerged index races, modify/delete passed")

    # A linked checkout has a gitfile plus its own index and operation
    # state. Keep a different staged change in the main checkout.
    main = root = home / "primary"
    root.mkdir()
    git("init", "-q", "-b", "main")
    git("config", "core.hooksPath", os.devnull)
    git("config", "user.name", "Tester")
    git("config", "user.email", "test@example.invalid")
    git("config", "core.quotepath", "false")
    git("config", "status.renames", "true")
    old = "nested/旧 [1].txt"
    new = "nested/新 [2].txt"
    text = "".join(f"int line_{i};\n" for i in range(20))
    (main / "nested").mkdir()
    (main / old).write_text(text)
    (main / "tracked").write_text("base\n")
    git("add", "--", ".")
    git("commit", "-qm", "base")
    linked = home / "linked tree"
    git("worktree", "add", "-q", "-b", "topic", str(linked))
    (main / "tracked").write_text("from main\n")
    git("commit", "-qam", "main")
    (main / "staged").write_text("unrelated\n")
    git("add", "--", "staged")
    primary = git("diff", "--cached")
    root = linked
    path = linked / "tracked"
    path.write_text("from topic\n")
    git("commit", "-qam", "topic")
    git("mv", "--", old, new)
    with editor(path, "from topic\n", **isolated) as (send, check):
        send(b"\x03grenamed\rindex diff\r", ("rename from " + old).encode())
        send(b"\x07", b"Cancelled")
        send(b"\x18g", b"1 changed path    1 staged    0 conflicts")
        send(b"", b"Staged changes")
        send(b"", ("from " + old).encode())
        send(b"d", ("rename from " + old).encode())
        send(b"", ("rename to " + new).encode())
        send(b"", b"Index diff")
        send(b"\x07", b"Cancelled")
        send(b"u", b"Type yes")
        (linked / new).write_text(text + "changed\n")
        git("add", "--", new)
        assert git("status", "--porcelain").startswith(b"R  ")
        send(b"yes\r", b"Git state changed")
        assert git("show", ":" + new) == (text + "changed\n").encode()
        send(b"gdchanged", b"+changed")
        send(b"\x07", b"Cancelled")
        send(b"uyes\r", b"Unstaged file")
        assert not git("diff", "--cached")
        assert git("show", ":" + old) == text.encode()
        assert (linked / new).read_text() == text + "changed\n"
        send(b"q", b"Cancelled")
    git("add", "-A")
    git("commit", "-qm", "rename")
    try:
        git("merge", "--no-edit", "main")
        raise AssertionError("expected merge conflict")
    except subprocess.CalledProcessError as error:
        assert error.returncode == 1
    with editor(path, path.read_text(), **isolated) as (send, check):
        send(b"\x18g", b"1 changed path    0 staged    1 conflict")
        send(b"", b"both modified")
        send(b"s", b"Resolve remaining conflict markers")
        send(b"q", b"Cancelled")
        check(mx("smerge-keep-lower"), "from main\n")
        send(b"\x18gsyes\r", b"Staged resolution")
        assert not git("ls-files", "-u")
        assert git("show", ":tracked") == b"from main\n"
        assert git("-C", str(main), "diff", "--cached") == primary
        send(b"q", b"Cancelled")
    print("Linked worktree rename diff, stale unstage, conflict review and isolated index passed")

    for competing in (True, False):
        # The two branches disagree on the same old path. Keep unrelated
        # staged bytes in the primary worktree throughout the review.
        main = root = home / ("competing" if competing else "removed")
        root.mkdir()
        git("init", "-q", "-b", "main")
        git("config", "core.hooksPath", os.devnull)
        git("config", "user.name", "Tester")
        git("config", "user.email", "test@example.invalid")
        (main / "old file").write_text(text)
        (main / "anchor").write_text("anchor\n")
        git("add", "--", ".")
        git("commit", "-qm", "base")
        linked = home / (main.name + " linked")
        git("worktree", "add", "-q", "-b", "topic", str(linked))
        if competing:
            git("mv", "--", "old file", "theirs")
        else:
            git("rm", "-q", "--", "old file")
        git("commit", "-qm", "other change")
        (main / "anchor").write_text("primary change\n")
        git("add", "--", "anchor")
        primary = git("diff", "--cached")
        root = linked
        git("mv", "--", "old file", "a mine")
        git("commit", "-qm", "our rename")
        try:
            git("merge", "--no-edit", "main")
            raise AssertionError("expected rename conflict")
        except subprocess.CalledProcessError as error:
            assert error.returncode == 1
        with editor(linked / "anchor", "anchor\n", **isolated) as (send, check):
            send(b"\x18g", b"rename/rename" if competing else b"rename/delete")
            send(b"", b"old file  ours a mine  theirs " + (b"theirs" if competing else b"(deleted)"))
            send(b"s", b"Type yes")
            status = git("status", "--porcelain")
            # A changed stage can retain all the same status letters.
            other = git("rev-parse", "HEAD:anchor").strip()
            subprocess.run(["git", "update-index", "--index-info"], cwd=root, check=True,
                           input=b"100644 " + other + b" 2\ta mine\n", env=dict(HOME=str(home), **isolated))
            assert git("status", "--porcelain") == status
            pending = git("ls-files", "-u")
            send(b"yes\r", b"Git state changed")
            assert git("ls-files", "-u") == pending
            send(b"gsyes\r", b"Staged resolution")
            assert git("show", ":a mine") == text.encode()
            assert git("ls-files", "-u") == b"".join(
                line for line in pending.splitlines(True) if not line.endswith(b"\ta mine\n"))
            assert git("-C", str(main), "diff", "--cached") == primary
            send(b"q", b"Cancelled")
    print("Competing renames, rename/delete and per-path index rechecks passed")

    # An absent path resolves a modify/delete conflict only after a
    # separate confirmation. Recreating it must invalidate that review.
    for deleted_by_us in (False, True):
        root = home / ("deleted-here" if deleted_by_us else "deleted-there")
        root.mkdir()
        git("init", "-q", "-b", "main")
        git("config", "core.hooksPath", os.devnull)
        git("config", "user.name", "Tester")
        git("config", "user.email", "test@example.invalid")
        anchor = root / "keep.c"
        victim = root / "old 文本.txt"
        anchor.write_text("unchanged\n")
        victim.write_text("base\n")
        git("add", "--", anchor.name, victim.name)
        git("commit", "-qm", "base")
        git("switch", "-qc", "topic")
        if deleted_by_us:
            victim.write_text("topic\n")
        else:
            victim.unlink()
        git("commit", "-qam", "topic side")
        git("switch", "-q", "main")
        if deleted_by_us:
            victim.unlink()
        else:
            victim.write_text("main\n")
        git("commit", "-qam", "main side")
        try:
            git("merge", "--no-edit", "topic")
            raise AssertionError("expected modify/delete conflict")
        except subprocess.CalledProcessError as error:
            assert error.returncode == 1
        before = git("ls-files", "-u", "-z")
        assert before.count(b"\0") == 2
        victim.unlink()
        with editor(anchor, "unchanged\n", **isolated) as (send, check):
            send(b"\x18g", b"deleted by us" if deleted_by_us else b"deleted by them")
            send(b"s", b"Resolve by staging deletion")
            send(b"no\r", b"Cancelled")
            assert git("ls-files", "-u", "-z") == before
            send(b"s", b"Resolve by staging deletion")
            victim.write_text("returned\n")
            send(b"yes\r", b"File changed")
            assert victim.read_text() == "returned\n" and git("ls-files", "-u", "-z") == before
            victim.unlink()
            send(b"gsyes\r", b"Staged resolution")
            assert not victim.exists() and not git("ls-files", "-u")
            assert not git("ls-files", "--", victim.name)
            assert git("show", ":" + anchor.name) == b"unchanged\n"
            send(b"q", b"Cancelled")
    print("Modify/delete resolution on both sides, cancellation and reappearing files passed")
