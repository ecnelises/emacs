# SPDX-License-Identifier: GPL-3.0-or-later
"""Only disposable local Git repositories. Nothing contacts a service."""
import os
from pathlib import Path
import shutil
import subprocess
from tempfile import TemporaryDirectory

from editor_pty import editor, undo

if not shutil.which("git"):
    print("Git unavailable")
    raise SystemExit


def mx(cmd):
    return b"\x1bx" + cmd.encode() + b"\r"


vc = b"\x18v"
with TemporaryDirectory(prefix="rev-git-") as tmp:
    root = Path(tmp).resolve()
    repo = root / "repo"
    repo.mkdir()
    env = dict(HOME=str(root), PATH="/usr/bin:/bin:/opt/homebrew/bin", GIT_CONFIG_NOSYSTEM="1",
               GIT_CONFIG_GLOBAL=os.devnull, GIT_TERMINAL_PROMPT="0", LC_ALL="C")
    isolated = {k: env[k] for k in ("PATH", "GIT_CONFIG_NOSYSTEM", "GIT_CONFIG_GLOBAL", "GIT_TERMINAL_PROMPT")}

    def git(*args, directory=repo):
        return subprocess.check_output(["git", *args], env=env, cwd=directory)

    git("init", "-q", "-b", "main")
    git("config", "user.name", "Fixture")
    git("config", "user.email", "repo@example.invalid")
    git("config", "core.hooksPath", os.devnull)
    path = repo / "-[thing] 中文.txt"
    other = repo / "neighbor.txt"
    original = "".join(f"Line {x}\n" for x in range(24)) + "Tail"
    before = original.replace("Line 1\n", "Before 😄\n")
    after = original.replace("Tail", "After")
    changed = before.replace("Tail", "After")
    path.write_text(original)
    other.write_text("untouched\n")
    git("add", "--", path.name, other.name)
    git("commit", "-qm", "First commit")

    def index():
        return git("show", ":" + path.name).decode()

    # Review a different file directly from a status row. Let Git split
    # nearby edits and ensure that shrinking context keeps all guards.
    close = original.replace("Line 6\n", "Nearby\n")
    nearby = close.replace("Line 1\n", "Before 😄\n")
    path.write_text(nearby)
    with editor(other, "untouched\n", **isolated) as (send, check):
        send(b"\x18g", b"Unstaged changes")
        send(b"h", b"Worktree diff   1 hunk ")
        # Renaming a branch changes neither diff, HEAD commit, file nor
        # index bytes. It still changes the context of a staging decision.
        send(b"s", b"Type yes")
        git("branch", "-m", "renamed")
        send(b"yes\r", b"Git state changed")
        assert index() == original
        git("branch", "-m", "main")
        send(b"g", b"Worktree diff   1 hunk ")
        send(b"C", b"Worktree diff   2 hunks")
        send(b"n", b"Hunk 2/2")
        send(b"s", b"Type yes")
        path.write_text("external\n" + nearby)
        send(b"yes\r", b"Git state changed")
        assert index() == original
        path.write_text(nearby)
        send(b"g", b"Worktree diff   2 hunks")
        send(b"nsyes\r", b"Staged hunk")
        assert index() == close and path.read_text() == nearby
        send(b"q", b"Diff closed")
        send(b"h", b"Worktree diff   1 hunk ")
        send(b"syes\r", b"Staged hunk")
        assert index() == nearby
        send(b"h", b"Index diff   1 hunk ")
        send(b"C", b"Index diff   2 hunks")
        send(b"u", b"Type yes")
        git("switch", "--detach", "-q")
        send(b"yes\r", b"Git state changed")
        assert index() == nearby
        git("switch", "-q", "main")
        send(b"g", b"Index diff   2 hunks")
        send(b"uyes\r", b"Unstaged hunk")
        assert index() == close
        send(b"uyes\r", b"Unstaged hunk")
        assert index() == original and git("diff", "--cached") == b""
        send(b"q", b"Cancelled")
        check(b"", "untouched\n", other)
    print("Magit status hunk review, context changes, stale file and return to status passed")

    with editor(path, changed, **isolated) as (send, check):
        send(vc + b"=", b"Worktree diff   2 hunks")
        send(b"n", b"Hunk 2/2")
        send(b"sno\r", b"Cancelled")
        assert index() == original
        send(b"syes\r", b"Staged hunk")
        assert index() == after and path.read_text() == changed
        send(b"q", b"Diff closed")
        send(mx("git-stage-hunk"), b"Worktree diff   1 hunk ")
        send(b"syes\r", b"Staged hunk")
        assert index() == changed
        send(mx("git-diff-staged"), b"Index diff   2 hunks")
        send(b"uyes\r", b"Unstaged hunk")
        assert index() == after and path.read_text() == changed
        send(b"uyes\r", b"Unstaged hunk")
        assert index() == original and git("diff", "--cached") == b""
        send(b"\x03gthing\rstage hunk\r", b"Worktree diff   2 hunks")
        send(b"s", b"Type yes")
        other.write_text("race\n")
        git("add", "--", other.name)
        send(b"yes\r", b"Git state changed")
        assert index() == original and git("show", ":" + other.name) == b"race\n"
        send(b"g", b"Worktree diff   2 hunks")
        send(b"s", b"Type yes")
        path.write_text("new\n" + changed)
        send(b"yes\r", b"Git state changed")
        assert index() == original and path.read_text() == "new\n" + changed
        path.write_text(changed)
        send(b"q", b"Diff closed")
        send(b"z" + vc + b"=s", b"Save changes")
        check(b"q" + undo, changed)
    print("Git worktree and index hunk review, literal paths, cancellation, disk and index races passed")
    git("add", "--", path.name)
    git("commit", "-qm", "Second commit 中文")
    head = git("rev-parse", "HEAD").decode().strip()
    with editor(path, changed, **isolated) as (send, check):
        screen = send(vc + b"l", b"Git log   2 commits")
        assert b"First commit" in screen and "Second commit 中文".encode() in screen
        send(b"w", b"Copied revision")
        detail = send(b"\r", b"Git revision")
        assert head.encode() in detail
        send(b"q", b"History closed")
        file = send(b"nf", b"Git revision")
        assert b"Line 1" in file
        send(b"q", b"History closed")
        send(b"g", b"Git log   2 commits")
        send(b"q", b"History closed")
        send(vc + b"L", b"Git log   2 commits")
        send(b"q", b"History closed")
        history = send(vc + b"h", b"Git revision")
        assert b"First commit" in history
        send(b"q", b"History closed")
        screen = send(b"X" + vc + b"g", b"Git blame")
        assert b"Uncommitted" in screen and b"Fixture" in screen, screen[-500:]
        send(b"\r", b"no committed revision")
        send(b"n\r", b"Git revision")
        send(b"q", b"History closed")
        send(b"o", b"Visited annotated line")
        send(vc + b"uno\r", b"Cancelled")
        send(vc + b"uyes\r", b"Restored HEAD")
        assert path.read_text() == changed
        check(undo, "X" + changed)
        check(undo, changed)
        send(vc + b"d", b"Git clean")
    print("Local log, commit, revision, region history, live blame, revert and return positions passed")

    feature = changed.replace("Before 😄", "Branch version")
    with editor(path, changed, **isolated) as (send, check):
        send(mx("git-create-branch") + b"-oops\r", b"Expected a Git name")
        send(vc + b"bcfeature/test\ryes\r", b"Created branch feature/test")
        send(vc + b"sv1.0\ryes\r", b"Created tag v1.0")
        assert git("rev-parse", "v1.0").strip() == head.encode()
        send(b"x" + vc + b"bsfeat\r", b"Save and widen")
        send(undo + vc + b"bsfeat\rno\r", b"Cancelled")
        assert git("branch", "--show-current") == b"main\n"
        send(vc + b"bsfeat\ryes\r", b"Switched to feature/test")
        assert git("branch", "--show-current") == b"feature/test\n"
        check(b"mine ", "mine " + changed)
        send(vc + b"iyes\r", b"Staged file")
        assert index() == "mine " + changed
        send(mx("git-stash") + b"a local stash\ryes\r", b"Stashed tracked changes")
        assert index() == path.read_text() == changed
        send(mx("git-stash-apply") + b"local\ryes\r", b"Applied stash")
        assert index() == path.read_text() == "mine " + changed
        assert b"local stash" in git("stash", "list")
        send(vc + b"v\rFixture feature\ryes\r", b"Committed staged changes")
        assert git("log", "-1", "--format=%s") == b"Fixture feature\n"
        screen = send(vc + b"bsmain\ryes\r", b"Switched to main")
        assert path.read_text() == changed and b"\x1b[2KLine 0" in screen
        send(vc + b"blfeat\r", b"refs/heads/feature/test   3 commits")
        send(b"q", b"History closed")
        screen = send(vc + b"mfeat\ryes\r", b"Merged feature/test")
        assert path.read_text() == "mine " + changed and b"mine Line 0" in screen, screen[-700:]
        send(vc + b"rv1.0\ryes\r", b"Detached at v1.0")
        assert path.read_text() == changed and git("branch", "--show-current") == b""
        send(vc + b"bsmain\ryes\r", b"Switched to main")
        assert path.read_text() == "mine " + changed
    print("Branch and tag creation, switching, dirty guards, stash/index, next-action commit and fast-forward passed")

    git("switch", "-q", "feature/test")
    path.write_text(feature)
    git("commit", "-am", "Alter feature", "-q")
    git("switch", "-q", "main")
    path.write_text(changed)
    git("commit", "-am", "Alter main", "-q")
    with editor(path, changed, **isolated) as (send, check):
        send(vc + b"mfeat\ryes\r", b"Git conflicts in 1 files")
        send(mx("magit-pull"), b"Git merge in progress (MERGE_HEAD)")
        assert b"<<<<<<< HEAD" in path.read_bytes()
        send(mx("git-mark-resolved"), b"Resolve remaining conflict markers")
        check(b"\x1b<\x03^n\x03^u", changed)
        send(mx("git-mark-resolved") + b"yes\r", b"Staged resolution")
        assert not git("ls-files", "-u")
        assert git("diff", "--cached") == b""
        send(mx("git-commit") + b"\rIntegrated conflict\ryes\r", b"Committed staged changes")
        assert len(git("rev-list", "--parents", "-1", "HEAD").split()) == 3
    print("Divergent merge, Smerge activation, saved marker guard and resolution staging passed")

    remote = root / "local.git"
    peer = root / "peer"
    git("clone", "--bare", "-q", str(repo), str(remote))
    git("remote", "add", "origin", str(remote))
    git("fetch", "-q", "origin")
    git("branch", "--set-upstream-to=origin/main", "main")
    git("clone", "-q", str(remote), str(peer))
    (peer / path.name).write_text("peer\n" + changed)
    git("-c", "user.name=Fixture", "-c", "user.email=f@example.invalid", "commit",
        "-qam", "Incoming", directory=peer)
    git("push", "-q", "origin", "main", directory=peer)
    with editor(path, changed, **isolated) as (send, check):
        send(mx("git-fetch") + b"ori\rno\r", b"Cancelled")
        assert git("rev-parse", "origin/main") == git("rev-parse", "HEAD")
        send(mx("git-fetch") + b"ori\ryes\r", b"Fetched origin")
        send(vc + b"I", b"Git incoming   1 commits")
        send(b"q", b"History closed")
        # A leftover commit reference and empty sequencer are not active operations.
        (repo / ".git/REBASE_HEAD").write_bytes(git("rev-parse", "HEAD"))
        (repo / ".git/sequencer").mkdir()
        send(mx("magit-pull") + b"yes\r", b"Updated main from origin")
        (repo / ".git/REBASE_HEAD").unlink(missing_ok=True)
        (repo / ".git/sequencer").rmdir()
        assert path.read_text() == "peer\n" + changed
        check(b"\x1b<local ", "local peer\n" + changed)
        send(vc + b"vyes\r", b"Staged file")
        send(vc + b"v\rOutgoing\ryes\r", b"Committed staged changes")
        send(vc + b"O", b"Git outgoing   1 commits")
        send(b"q", b"History closed")
        send(vc + b"Pno\r", b"Cancelled")
        assert git("rev-parse", "HEAD", directory=remote) != git("rev-parse", "HEAD")
        send(vc + b"Pyes\r", b"Pushed ")
        assert git("rev-parse", "HEAD", directory=remote) == git("rev-parse", "HEAD")
    print("Fetch, incoming, fast-forward pull, outgoing and explicit push verified on a disposable bare repository")

    # The worktree is linked through a .git file. A push may not silently
    # change a different remote ref, and a pull must never invent a merge.
    linked = root / "linked folder"
    git("worktree", "add", "-q", str(linked), "feature/test")
    current = path.read_text()
    with editor(path, current, **isolated) as (send, check):
        send(vc + b"wwlinked\r", b"Visited worktree")
        send(vc + b"d", b"Git clean  feature/test")
        send(vc + b"l", b"Git log   4 commits")
        send(b"q", b"History closed")
    git("pull", "--ff-only", "-q", directory=peer)
    (peer / other.name).write_text("remote diverged\n")
    git("-c", "user.name=Fixture", "-c", "user.email=f@example.invalid", "commit",
        "-qam", "Remote divergence", directory=peer)
    git("push", "-q", "origin", "main", directory=peer)
    other.write_text("local diverged\n")
    git("commit", "-qam", "Local divergence")
    upstream, local = git("rev-parse", "HEAD", directory=remote), git("rev-parse", "HEAD")
    with editor(path, current, **isolated) as (send, check):
        send(vc + b"Pyes\r", b"Git push failed")
        send(vc + b"+yes\r", b"git merge exited")
        assert upstream == git("rev-parse", "HEAD", directory=remote)
        assert local == git("rev-parse", "HEAD")
        assert other.read_text() == "local diverged\n" and git("status", "--porcelain") == b""
    print("Linked worktree visits and divergent push/pull refusal verified")
