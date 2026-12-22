# SPDX-License-Identifier: GPL-3.0-or-later
"""Compare draft position maps with a list of boundary markers."""
from ctypes import CDLL, c_void_p, c_size_t, c_ssize_t, c_char_p, c_int
from random import Random
import sys

lib = CDLL(sys.argv[1])
P, N = c_void_p, c_size_t


def ffi(name, result, *args):
    fn = getattr(lib, "cf_text_" + name)
    fn.argtypes = list(args)
    fn.restype = result
    return fn


new = ffi("new", P, c_char_p, N)
branch = ffi("branch", P, P)
free = ffi("free", None, P)
replace = ffi("replace", c_int, P, N, N, c_char_p, N)
commit = ffi("commit", c_int, P)
join = ffi("join_edits", None, P, P)
relocate = ffi("relocate", c_ssize_t, P, P, N)
restrict = ffi("restrict", c_int, P, N, N, c_int)
total = ffi("total", N, P)
rng = Random(67393)


def check(old, fresh, splices):
    # Each bucket contains the markers in the corresponding gap between
    # characters. Replacements collapse interior markers onto the left.
    gaps = [[n] for n in range(total(old) + 1)]
    for a, b, k in splices:
        if b > a:
            for swallowed in gaps[a+1:b]:
                gaps[a].extend(swallowed)
            if k:
                gaps[a+1:b] = [[] for _ in range(k-1)]
            else:
                gaps[a].extend(gaps[b])
                del gaps[a+1:b+1]
        else:
            gaps[a+1:a+1] = [[] for _ in range(k)]
    assert len(gaps) == total(fresh) + 1
    for pos, marks in enumerate(gaps):
        for mark in marks:
            assert relocate(old, fresh, mark) == pos, (splices, mark, pos)
    assert relocate(old, fresh, total(old) + 1) == -1


def sample(source, text, n):
    current = branch(source)
    changes = []
    start = rng.randrange(6)
    assert restrict(current, start, len(text) - 2, 0)
    for i in range(n):
        after = branch(current)
        single = []
        for _ in range(rng.randint(1, 3)):
            pairs = sorted(rng.sample(range(start, len(text) - 1), 2 * min(3, (len(text)-start-1)//2)))
            if not pairs:
                pairs = [start, start]
            edits = []
            for a, b in zip(pairs[::2], pairs[1::2]):
                s = rng.choice(["a", "café", "😀字", "", "zzzzz"])
                if not s and a == b:
                    s = "x"
                if rng.random() < 0.5 and s:
                    b = a
                data = s.encode()
                assert replace(after, a-start, b-start, data, len(data))
                edits.append((a, b, s))
            assert commit(after)
            for a, b, s in reversed(edits):
                text = text[:a] + s + text[b:]
                single.append((a, b, len(s)))
        check(current, after, single)
        check(after, current, [(a, a+k, b-a) for a, b, k in reversed(single)])
        if i:
            join(current, after)
        free(current)
        current = after
        changes.extend(single)
    assert restrict(current, 0, 0, 1)
    check(source, current, changes)
    check(current, source, [(a, a+k, b-a) for a, b, k in reversed(changes)])
    free(current)


for trial in range(400):
    text = "咖啡x\U0001f642" * rng.randint(5, 15)
    raw = text.encode()
    base = new(raw, len(raw))
    sample(base, text, rng.randint(1, 20))
    free(base)

print("400 grouped histories passed, including disjoint edits, restrictions, undo and redo")
