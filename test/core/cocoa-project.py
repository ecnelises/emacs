# SPDX-License-Identifier: GPL-3.0-or-later
"""Measure the Cocoa project picker in a disposable 100,000-file worktree."""
import argparse
import os
from pathlib import Path
import statistics
import subprocess
import tempfile
import time


def populate(root, env):
    root.mkdir()
    subprocess.run(["git", "init", "-q", root], env=env, check=True)
    (root / "entry.c").write_text("int main(void) { return 0; }\n")
    for directory in range(1000):
        sub = root / f"src{directory:04d}"
        sub.mkdir()
        for index in range(0 if directory else 1, 100):
            (sub / f"file{index:04d}.c").touch()
    subprocess.run(["git", "-C", root, "add", "--all"], env=env, check=True)


def measure(args, home):
    env = {k: v for k, v in os.environ.items()
           if not k.startswith(("CHEZ_", "CF_UI_", "MTL_", "METAL_", "EMACS_", "XDG_", "GIT_"))}
    env.update(HOME=str(home), XDG_CONFIG_HOME=str(home), CHEZ_EDITOR_STATE="off",
               CHEZ_EDITOR_TEST_BACKGROUND="1", CF_UI_PROBE=str(args.probe.resolve()),
               EMACS_COCOA_METAL=args.renderer, GIT_CONFIG_NOSYSTEM="1")
    if args.fixture:
        root = args.fixture.resolve(strict=True)
    else:
        root = home / "project"
        populate(root, env)
    entry = root / "entry.c"
    if not (root / ".git").is_dir() or not entry.is_file():
        raise ValueError("Expected a disposable Git worktree containing entry.c")
    profile = home / "profile.scm"
    profile.write_text((args.share / "init.scm").read_text() + """
(load-shared-object (getenv "CF_UI_PROBE"))
((foreign-procedure "cf_ui_project" (int int double) void)
 100000 (string->number (getenv "CF_UI_ROUNDS")) (string->number (getenv "CF_UI_START")))
""")
    env["CF_UI_ROUNDS"] = str(args.rounds)
    cmd = [args.editor.resolve(), "--gui", f"--scheme-init={profile}", entry]
    env["CF_UI_START"] = str(time.monotonic())
    proc = subprocess.run(cmd, cwd=home, env=env, text=True, capture_output=True,
                          timeout=45 + args.rounds * 15)
    samples = [line.split()[1:] for line in proc.stdout.splitlines() if line.startswith("PROJECT ")]
    if proc.returncode or [int(row[0]) for row in samples] != list(range(1, args.rounds + 1)):
        raise RuntimeError(f"Project probe failed ({proc.returncode})\n{proc.stderr[-1000:]}")
    columns = ["launch", "list", "first_filter", "backspace", "cancel_filter", "cancel_scan"]
    if any(len(row) != len(columns) + 1 for row in samples):
        raise ValueError("Incomplete project timing")
    for i, key in enumerate(columns, 1):
        series = [float(row[i]) for row in samples]
        if min(series) <= 0:
            raise ValueError(f"Invalid {key} timing")
        if key == "launch":
            print("launch ms", series[0])
        else:
            print(key, "ms", series, "median", round(statistics.median(series), 3), "max", max(series))
            if key == "list" and len(series) > 1:
                print("subsequent lists median ms", round(statistics.median(series[1:]), 3))


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    for name in ("editor", "probe", "share"):
        parser.add_argument(name, type=Path)
    parser.add_argument("--fixture", type=Path, help="reuse a prebuilt test worktree")
    parser.add_argument("--renderer", choices=["metal", "appkit"], default="metal")
    parser.add_argument("--rounds", type=int, default=10)
    args = parser.parse_args()
    if not 1 <= args.rounds <= 100:
        parser.error("expected 1 to 100 rounds")
    with tempfile.TemporaryDirectory(prefix="rev-picker-") as directory:
        measure(args, Path(directory).resolve())
