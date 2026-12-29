# SPDX-License-Identifier: GPL-3.0-or-later
"""Manual terminal latency probe, with a file inside a large Git worktree.

Run with --embedded, the editor, its Scheme directory and the file.
An optional ASCII argument types a common prefix one character at a time,
then deletes it. Optionally follow the prefix with the number of trials
(default 10). Use two trials per process when alternating editor builds.
The PTY uses a temporary home and opens the supplied file without saving.
"""
from pathlib import Path
from statistics import median
import sys
from tempfile import TemporaryDirectory
from time import perf_counter, perf_counter_ns, sleep

from editor_pty import cancel, editor

start = Path(sys.argv[4]).resolve(strict=True)
if not start.is_file():
    raise ValueError("Expected a file inside a test project")
query = sys.argv[5] if len(sys.argv) > 5 else "s"
trials = int(sys.argv[6]) if len(sys.argv) > 6 else 10
if trials < 1:
    raise ValueError("Expected at least one trial")
if not query or not query.isascii() or not query.isprintable() or len(query) > 64:
    raise ValueError("Use a nonempty printable ASCII prefix of at most 64 characters")
find = b"\x18pf"
elapsed = {"list": [], "cancel": [], "filter": [], "backspace": []}
per_key = {"filter": [], "backspace": []}


def type_prefix(backward=False):
    name = "backspace" if backward else "filter"
    begin = perf_counter()
    for i in (reversed(range(len(query))) if backward else range(len(query))):
        key = b"\x7f" if backward else query[i].encode()
        expected = query[:i] if backward else query[:i + 1]
        t = perf_counter()
        send(key, b"Filter: " + expected.encode(), 10)
        per_key[name].append(round((perf_counter() - t) * 1000, 2))
    elapsed[name].append(round((perf_counter() - begin) * 1000, 2))


def measure(name, keys, marker):
    begin = perf_counter()
    output = send(keys, marker, 10)
    elapsed[name].append(round((perf_counter() - begin) * 1000, 2))
    return output


def on_spawn(pid, started):
    global launch
    launch = started


with TemporaryDirectory() as tmp:
    with editor(Path(tmp) / "home.txt", "", initial=start, on_spawn=on_spawn) as (send, check):
        print("launch to greeting ms", round((perf_counter_ns() - launch) / 1e6, 2))
        for trial in range(trials):
            data = measure("list", find, b"Filter: ")
            if b"Files 1/" not in data:
                raise AssertionError(data[-400:])
            type_prefix()
            type_prefix(backward=True)
            send(cancel, b"Cancelled")
            send(find, b"Reading project files")
            # Alternate the Git query and the subsequent path checks.
            if trial % 2:
                sleep(.2)
            data = measure("cancel", cancel, b"Cancelled")
            if b"Filter: " in data:
                raise AssertionError("Scan already complete. Try a larger project.")
print("first list ms", elapsed["list"][0], "first filter key ms", per_key["filter"][0])
if trials > 1:
    print("subsequent lists median ms", median(elapsed["list"][1:]))
for name, samples in elapsed.items():
    print(name, "ms", samples, "median", median(samples), "max", max(samples))
for name, samples in per_key.items():
    print(name, len(samples), "keys, ms each, median", median(samples),
          "p95", sorted(samples)[(len(samples) * 95 - 1) // 100], "max", max(samples))
