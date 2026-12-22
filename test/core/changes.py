# SPDX-License-Identifier: GPL-3.0-or-later
"""Check native edit scripts against an independent quadratic reference."""
from ctypes import CDLL, c_char_p, c_int, c_size_t, c_uint32, c_void_p
from itertools import product
from random import Random
import sys

diff = CDLL(sys.argv[1]).cf_diff_ranges
diff.argtypes = [c_char_p, c_size_t, c_char_p, c_size_t, c_int, c_void_p, c_size_t]
diff.restype = c_int


def script(a, b, flags):
    x, y = a.encode(), b.encode()
    args = x, len(x), y, len(y), flags
    count = diff(*args, None, 0)
    assert count >= 0
    rows = ((c_uint32 * 4) * count)()
    assert diff(*args, rows, count) == count
    return [tuple(r) for r in rows]


def check(a, b):
    prev = list(range(len(b) + 1))
    for i, x in enumerate(a):
        row = [i + 1]
        for j, y in enumerate(b):
            row.append(prev[j] if x == y else min(prev[j + 1], row[-1]) + 1)
        prev = row
    edits = script(a, b, 2)
    ax = bx = cost = 0
    for i, j, k, l in edits:
        assert ax <= i <= j <= len(a) and bx <= k <= l <= len(b)
        assert a[ax:i] == b[bx:k] and (i < j or k < l)
        cost += j - i + l - k
        ax, bx = j, l
    assert a[ax:] == b[bx:]
    assert cost == prev[-1], (a, b, edits, prev[-1])


samples = ["".join(s) for n in range(7) for s in product("ab", repeat=n)]
for a in samples:
    for b in samples:
        check(a, b)
random = Random(31)
for _ in range(1500):
    a, b = ("".join(random.choices("abc🎵文\r\n \0", k=random.randrange(52))) for _ in range(2))
    check(a, b)
assert script("a\nb\n", "a\nb", 0) == [(1, 2, 1, 2)]
assert script("a\nb\n", "a\r\n\tb \n", 1) == []
assert script("a\nb\n", "a\nb\n ", 1) == [(2, 2, 2, 3)]
a = "A\n" * 100000
b = "B\n" * 100000
assert script(a + "end\n", b + "end\n", 0) == [(0, 100000, 0, 100000)]
assert script(a + b, a + "mid\n" + b, 0) == [(100000, 100000, 100000, 100001)]
print(len(samples) ** 2 + 1500, "minimal scripts, CRLF, Unicode and large files passed")
