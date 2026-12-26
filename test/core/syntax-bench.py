# SPDX-License-Identifier: GPL-3.0-or-later
"""Time the native syntax boundary using explicitly supplied trusted modules.

Write one JSON line per trial to stdout. With --baseline, alternate the
order of the two libraries and check every packed span before reporting.
No editor UI, Scheme decoding, or module downloads are involved.
"""
import argparse
import ctypes as c
from hashlib import sha256
import json
import os
from pathlib import Path
import random
import time


class Parser:
    def __init__(self, library):
        self.parse = c.CDLL(str(library.resolve())).cf_parse_source
        self.parse.argtypes = [c.c_char_p, c.c_char_p, c.c_char_p, c.c_size_t, c.c_void_p, c.c_size_t]
        self.parse.restype = c.c_int
        self.spans = c.create_string_buffer(12 * 131072)

    def run(self, directory, language, source):
        size = len(source)
        cpu = time.thread_time_ns()
        start = time.perf_counter_ns()
        count = self.parse(directory, language, source, size, self.spans, 131072)
        elapsed = time.perf_counter_ns() - start
        thread_ns = time.thread_time_ns() - cpu
        if not 0 <= count <= 131072:
            raise ValueError(f"Cannot parse {language!r} ({size} bytes), check the runtime and grammar")
        return elapsed, thread_ns, count, sha256(self.spans[:12 * count]).hexdigest()


cases = (
    ("cpp", b"int value = 42;\n" * 2500),
    ("cpp", b"int value = 42;\n" * 32766),
    ("cpp", b"void a(int x) { f(x); }\n" * 12000),
    ("ruby", b"def a(x)\n x + 1\nend\n" * 12000),
    ("swift", b"func a(_ x:Int) -> Int { x + 1 }\n" * 4500),
)


def trial(parser, directory, language, source):
    inputs = (source, source, source + b" ", b" " + source, source, source)
    phases = ("cold", "same", "append", "move", "restore", "repeat")
    runs = {key: parser.run(directory, language, text) for key, text in zip(phases, inputs)}
    if not runs["cold"][2] or any(runs[k][2:] != runs["cold"][2:] for k in ("same", "restore", "repeat")):
        raise ValueError(f"Span mismatch after reusing or restoring {language!r} source")
    return runs


def verify_edits(directory, language, parsers):
    # Include incomplete syntax, non-ASCII prefixes and punctuation
    # inside identifiers where a visible parent or a field may change.
    samples = {
        "cpp": "class C { int sum(int); };\nint C::sum(int a) { return a+1; }",
        "ruby": "class C\n def self.sum!(a)\n @n += a # 中文\n end\nend\n",
        "swift": "struct C { func sum(_ a:Int) -> Int { a+1 } }\nlet x = C().sum(3)",
    }
    rand = random.Random(803240)
    for i in range(200):
        text = samples[language]
        for step in range(6):
            source = text.encode()
            results = [parser.run(directory, language.encode(), source)[2:] for parser in parsers]
            if results[0] != results[1]:
                raise ValueError(f"Span mismatch in {language}, edit sequence {i}, step {step}")
            pos = rand.randrange(len(text) + 1)
            token = rand.choice(("", "😀", "/*", "\n", '"', "中文", "2", " ", ")", "{}", "//", "#", "_", "["))
            text = text[:pos] + token + text[pos + rand.randrange(5):]


def main():
    cli = argparse.ArgumentParser(description=__doc__)
    cli.add_argument("library", type=Path)
    cli.add_argument("--grammar-dir", required=True, type=Path)
    cli.add_argument("--baseline", type=Path)
    cli.add_argument("--language", action="append", choices=("cpp", "ruby", "swift"))
    cli.add_argument("--rounds", type=int, default=8)
    args = cli.parse_args()
    if args.rounds < 1:
        cli.error("expected positive --rounds")
    directory = os.fsencode(args.grammar_dir.resolve(strict=True))
    languages = args.language or ["cpp", "ruby", "swift"]
    parsers = {"candidate": Parser(args.library)}
    if args.baseline:
        parsers["baseline"] = Parser(args.baseline)
        for language in languages:
            verify_edits(directory, language, parsers.values())
    step = 0
    for language, source in cases:
        if language not in languages:
            continue
        for index in range(args.rounds):
            # Change the directory spelling to force a fresh grammar and
            # tree while leaving the same modules in the OS file cache.
            step += 1
            spelling = directory + b"/." * (1 + step % 3)
            order = list(parsers) if index % 2 == 0 else list(reversed(parsers))
            timings = {}
            cpu = {}
            expected = None
            for name in order:
                runs = trial(parsers[name], spelling, language.encode(), source)
                spans = {k: v[2:] for k, v in runs.items()}
                if expected is not None and expected != spans:
                    raise ValueError(f"Packed spans differ for {language} with {len(source)} bytes")
                expected = spans
                timings[name] = {k: v[0] for k, v in runs.items()}
                cpu[name] = {k: v[1] for k, v in runs.items()}
            print(json.dumps(dict(language=language, size=len(source), round=index + 1, order=order,
                                  spans=expected, ns=timings, thread_ns=cpu)), flush=True)


if __name__ == "__main__":
    main()
