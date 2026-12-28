# SPDX-License-Identifier: GPL-3.0-or-later
"""Manual terminal latency probe, with a file inside a large Git worktree.

Run with --embedded, the editor, its Scheme directory and the file.
The PTY uses a temporary home and opens the supplied file without saving.
"""
from pathlib import Path
from statistics import median
import sys
from tempfile import TemporaryDirectory
from time import perf_counter, sleep

from editor_pty import cancel, editor

start = Path(sys.argv[4]).resolve(strict=True)
if not start.is_file():
    raise ValueError("Expected a file inside a test project")
find = b"\x18pf"
elapsed = {"list": [], "cancel": [], "filter": [], "backspace": []}


def measure(name, keys, marker):
    begin = perf_counter()
    output = send(keys, marker, 10)
    elapsed[name].append(round((perf_counter() - begin) * 1000, 2))
    return output


with TemporaryDirectory() as tmp:
    with editor(Path(tmp) / "home.txt", "", initial=start) as (send, check):
        for trial in range(10):
            data = measure("list", find, b"Filter: ")
            if b"Files 1/" not in data:
                raise AssertionError(data[-400:])
            measure("filter", b"s", b"Filter: s")
            measure("backspace", b"\x7f", b"Filter: ")
            send(cancel, b"Cancelled")
            send(find, b"Reading project files")
            # Alternate the Git query and the subsequent path checks.
            if trial % 2:
                sleep(.2)
            data = measure("cancel", cancel, b"Cancelled")
            if b"Filter: " in data:
                raise AssertionError("Scan already complete. Try a larger project.")
for name, samples in elapsed.items():
    print(name, "ms", samples, "median", median(samples), "max", max(samples))
