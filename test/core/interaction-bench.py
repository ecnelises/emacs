# SPDX-License-Identifier: GPL-3.0-or-later
"""Repeatable PTY editing measurements. Never report these as screen latency.

Use --embedded EXE SHARE --output new.jsonl. Each trial has its own
documents, profile and state. Neither typed text nor paths enter the log.
"""
import argparse
import json
import math
from pathlib import Path
import sys
from tempfile import TemporaryDirectory
import time


def diagnostics():
    """Publish the same 32 diagnostics on each document synchronization."""
    rx, tx = sys.stdin.buffer, sys.stdout.buffer
    items = [dict(message="issue", severity=2,
                  range=dict(start=dict(line=i, character=0), end=dict(line=i, character=1)))
             for i in range(32)]
    while header := rx.readline():
        size = int(header.split(b":")[1])
        assert rx.readline() == b"\r\n"
        request = json.loads(rx.read(size))
        method = request["method"]
        if method == "initialize":
            reply = dict(id=request["id"], result=dict(capabilities={}))
        elif method in ("textDocument/didOpen", "textDocument/didChange"):
            doc = request["params"]["textDocument"]
            reply = dict(method="textDocument/publishDiagnostics",
                         params=dict(uri=doc["uri"], version=doc["version"], diagnostics=items))
        elif method == "shutdown":
            reply = dict(id=request["id"], result=None)
        elif method == "exit":
            break
        else:
            continue
        body = json.dumps(dict(jsonrpc="2.0", **reply)).encode()
        tx.write(f"Content-Length: {len(body)}\r\n\r\n".encode() + body)
        tx.flush()
        if "method" in reply:
            with open("replies", "ab") as fp:
                fp.write(b".")


if sys.argv[1:] == ["--diagnostics"]:
    diagnostics()
    sys.exit()

try:
    import psutil
except ImportError:
    psutil = None

SHOW = b"\x1b[?25h"
CASES = ("blank", "scheme", "scheme-plain", "three", "long", "buffers",
         "cpp", "cpp-diagnostics", "large-cpp", "large-scheme", "org")
TAILS = ("large-cpp-tail", "large-scheme-tail", "org-tail")
LOOKUPS = ("org-backlinks",)
BOUNDARIES = {f"cpp-{unit}-{position}": (size + delta, unit == "512k")
              for unit, size in (("64k", 65536), ("512k", 524288))
              for position, delta in (("below", -1), ("edge", 0), ("above", 1))}


def fixture(root, case):
    if case in TAILS:
        case = case[:-5]
    extras = []
    profile = ""
    suffix, content = "txt", ""
    if case in ("scheme", "scheme-plain", "three", "large-scheme"):
        suffix = "scm"
        content = "(define (f x) (+ x 1))\n" * (100000 if case == "large-scheme" else 1536)
        if case == "scheme-plain":
            profile = "(import (cf extensions)) (set-default! 'syntax-highlighting #f)"
    if case == "long":
        content = "x" * 1048576
    if case == "org":
        suffix, content = "org", "Notes\n" + "* TODO 计划 😀\n正文\n" * 10000
    if case == "org-backlinks":
        suffix, content = "org", "* Design\n:PROPERTIES:\n:ID: stable\n:CUSTOM_ID: main\n:END:\n"
        (root / "org").mkdir()
        data = "".join(f"* Heading-{i}\nSome words [[id:unrelated-{i % 50}]] and more words.\n"
                       for i in range(9999))
        (root / "org/links.org").write_text(data + "* OnlyHit\n[[id:stable]]\n")
    if case == "buffers":
        for i in range(99):
            other = root / f"b{i}.txt"
            other.write_text("notes\n")
            extras.append(other)
    if case in ("cpp", "cpp-diagnostics", "large-cpp"):
        suffix = "cpp"
        content = "int value = 42;\n" * (100000 if case == "large-cpp" else 1536)
        if case == "cpp-diagnostics":
            (root / ".chez-project").touch()
            program, stub = map(lambda arg: json.dumps(str(arg)), (sys.executable, Path(__file__).resolve()))
            profile = f"""(editor-server! 'cpp {program} {stub} "--diagnostics")"""
    if case in BOUNDARIES:
        size, byte_limit = BOUNDARIES[case]
        suffix, content = "cpp", "int answer() {\nreturn 42;\n}\n// 中文 😀\n"
        left = size - (len(content.encode()) if byte_limit else len(content))
        line = "int value = 42;\n"
        content += line * (left // len(line)) + " " * (left % len(line))
    return root / ("bench." + suffix), content, extras, profile


def trial(case, round_id, args):
    from editor_pty import editor, save, undo
    with TemporaryDirectory() as tmp:
        root = Path(tmp)
        path, content, companions, profile = fixture(root, case)
        row = dict(case=case, round=round_id, insert_ns=[], delete_ns=[], other_frames=0,
                   rss_samples=[], replies=0)
        launched = []

        def spawned(pid, start):
            launched.extend((pid, start))

        def sample():
            if proc:
                row["rss_samples"].append([len(row["insert_ns"]), proc.memory_info().rss])

        env = {"CHEZ_EDITOR_GRAMMARS": str(args.grammar_dir)} if args.grammar_dir else {}
        with editor(path, content, profile, size=(30, 140), companions=companions,
                    on_spawn=spawned, **env) as (send, check):
            def response(keys, wanted=None):
                start = time.perf_counter_ns()
                frame = send(keys, SHOW, 15)
                while True:
                    stop = time.perf_counter_ns()
                    # Horizontal scrolling pins the visual cursor to the
                    # right edge. Verify the *expected* logical column
                    # even on warmup so idle repaints cannot invert it.
                    if wanted is None or wanted in frame:
                        return stop - start
                    row["other_frames"] += 1
                    if stop - start > 15_000_000_000:
                        raise RuntimeError("Cursor did not reach the expected position")
                    frame = send(b"", SHOW, 15)

            response(b"")
            row["launch_ns"] = time.perf_counter_ns() - launched[1]
            proc = psutil.Process(launched[0]) if psutil else None
            if case in BOUNDARIES:
                row["scalars"] = len(content)
                row["bytes"] = len(content.encode())
                start = time.perf_counter_ns()
                status = send(b"\x03li", SHOW, 15)
                row["syntax_info_ns"] = time.perf_counter_ns() - start
                row["backend"] = next((b for b in ("Tree-sitter", "Scheme")
                                       if (b + " cpp   ").encode() in status), None)
                if row["backend"] is None:
                    raise RuntimeError("syntax-info did not report a C++ backend")
                response(b"\x0e", b"  2:1  ")
                row["indent_ns"] = response(b"\t", b"  2:3  ")
                send(save, b"Saved")
                response(b"")
                if path.read_bytes() != content.replace("return", "  return", 1).encode():
                    raise RuntimeError("Incorrect indentation")
                response(undo)
                response(b"\x10", b"  1:1  ")
            if case == "three":
                for key in (b"\x183", b"\x03ws"):
                    send(b"\x07" + key, b"C-x o other pane")
                    response(b"")
            col = 1 + (len(content) if case == "long" else 0)
            line = 1 + (content.count("\n") if case in TAILS else 0)
            positions = [f"  {line}:{col + i}  ".encode() for i in range(9)]
            deleted, inserted = positions[:2]
            if case == "long":
                response(b"\x05", deleted)
            if case in TAILS:
                row["jump_ns"] = response(b"\x1b>", deleted)
            if case == "org-backlinks":
                def lookup():
                    elapsed = response(b"\x1bxorg-occur-link-in-agenda-files\r", b"OnlyHit")
                    response(b"q", b"Cancelled")
                    return elapsed

                row["cold_lookup_ns"] = lookup()
                row["lookup_ns"] = []
            if case == "cpp-diagnostics":
                send(b"\x03ls", b"ready  1 documents")
                send(b"\x03ln", b"Diagnostics 1/32")
                response(b"")
                send(b"\x07", b"Cancelled")
                response(b"")
            if args.idle and proc:
                before = proc.cpu_times()
                start = time.monotonic()
                time.sleep(args.idle)
                after = proc.cpu_times()
                row["idle_cpu_pct"] = round(100 * (after.user + after.system - before.user - before.system)
                                            / (time.monotonic() - start), 4)
            for _ in range(6):
                response(b"v", inserted)
                response(b"\x7f", deleted)
            sample()
            start = time.monotonic()
            while (time.monotonic() - start < args.duration if args.duration
                   else len(row["insert_ns"]) < args.pairs):
                if args.rate:
                    delay = start + len(row["insert_ns"]) / args.rate - time.monotonic()
                    if delay > 0:
                        time.sleep(delay)
                # Consecutive self-inserts exercise a shared undo group.
                count = len(row["insert_ns"])
                burst = min(8, args.pairs - count) if case in TAILS and not (args.duration or args.rate) else 1
                for i in range(burst):
                    row["insert_ns"].append(response(b"v", positions[i + 1]))
                for i in reversed(range(burst)):
                    row["delete_ns"].append(response(b"\x7f", positions[i]))
                if case == "org-backlinks":
                    row["lookup_ns"].append(lookup())
                if len(row["insert_ns"]) // 100 != count // 100:
                    sample()
                    if args.duration and len(row["insert_ns"]) % 1000 == 0:
                        completed = len(row["insert_ns"])
                        elapsed = round(1000 * (time.monotonic() - start), 2)
                        if args.checkpoints:
                            # Separate from the validated runs. An interrupted
                            # session has not yet checked the file on disk.
                            # Append only the latest block to keep I/O linear.
                            part = dict(case=case, round=round_id, completed=completed,
                                        elapsed_ms=elapsed, incomplete=True,
                                        rss_samples=row["rss_samples"][-10:],
                                        other_frames=row["other_frames"])
                            for field in ("insert_ns", "delete_ns", "lookup_ns"):
                                if field in row:
                                    part[field] = row[field][-1000:]
                            with (args.checkpoints / f"{case}-{round_id}.jsonl").open("a") as fp:
                                print(json.dumps(part), file=fp)
                        print(case, completed, "pairs", elapsed, "ms", file=sys.stderr, flush=True)
            row["elapsed_ms"] = round(1000 * (time.monotonic() - start), 2)
            sample()
            if case == "cpp-diagnostics":
                row["replies"] = (root / "replies").stat().st_size
            check(b"", content)
        return row


def summarize(rows):
    def describe(times):
        ms = sorted(t / 1e6 for t in times)
        percentiles = [round(ms[math.ceil(len(ms) * q / 100) - 1], 4) for q in (50, 95, 99)]
        return dict(n=len(ms), p50_p95_p99_ms=percentiles,
                    over_16_33_100_ms=[sum(t > limit for t in ms) for limit in (16, 33, 100)])

    for case in sorted({r["case"] for r in rows}):
        runs = [r for r in rows if r["case"] == case]
        result = dict(case=case, launches=len(runs),
                      launch=describe([r["launch_ns"] for r in runs]),
                      insert=describe([t for r in runs for t in r["insert_ns"]]),
                      delete=describe([t for r in runs for t in r["delete_ns"]]),
                      extra_frames=sum(r["other_frames"] for r in runs),
                      diagnostic_batches=sum(r["replies"] for r in runs))
        samples = [b for r in runs for _, b in r["rss_samples"]]
        if case in TAILS:
            result["jump"] = describe([r["jump_ns"] for r in runs])
        if case == "org-backlinks":
            result["cold_lookup"] = describe([r["cold_lookup_ns"] for r in runs])
            result["lookup"] = describe([t for r in runs for t in r["lookup_ns"]])
        if case in BOUNDARIES:
            result["backends"] = sorted({r["backend"] for r in runs})
            result["syntax_info"] = describe([r["syntax_info_ns"] for r in runs])
            result["indent"] = describe([r["indent_ns"] for r in runs])
        idle = [r["idle_cpu_pct"] for r in runs if "idle_cpu_pct" in r]
        if idle:
            result["idle_cpu_pct"] = idle
        if samples:
            result["peak_sampled_rss"] = max(samples)
            result["rss_delta"] = [r["rss_samples"][-1][1] - r["rss_samples"][0][1] for r in runs]
        print(json.dumps(result), flush=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--embedded", nargs=2, metavar=("EXE", "SHARE"))
    parser.add_argument("--output", type=Path)
    parser.add_argument("--summarize", type=Path)
    parser.add_argument("--case", dest="cases", action="append", choices=CASES + TAILS + LOOKUPS + tuple(BOUNDARIES))
    parser.add_argument("--boundaries", action="store_true", help="all six C++ parser and paint boundaries")
    parser.add_argument("--grammar-dir", type=Path, help="absolute directory of trusted Tree-sitter modules")
    parser.add_argument("--rounds", type=int, default=5)
    parser.add_argument("--pairs", type=int, default=200)
    parser.add_argument("--duration", type=float, default=0, help="seconds per trial, replaces --pairs")
    parser.add_argument("--checkpoints", type=Path,
                        help="new directory for unverified progress every 1000 pairs in a timed run")
    parser.add_argument("--rate", type=float, default=0, help="pairs per second, default unpaced")
    parser.add_argument("--idle", type=float, default=0, help="idle CPU sampling interval in seconds")
    args = parser.parse_args()
    if args.summarize:
        rows = [json.loads(s) for s in args.summarize.read_text().splitlines()]
        if any(row.get("incomplete") for row in rows):
            parser.error("a checkpoint is not a verified timing run")
        summarize(rows)
        return
    if not args.embedded or sys.argv[1] != "--embedded" or not args.output:
        parser.error("start with --embedded EXE SHARE and supply --output")
    if min(args.rounds, args.pairs) < 1 or min(args.duration, args.idle, args.rate) < 0:
        parser.error("invalid sample count, interval or rate")
    if args.grammar_dir and (not args.grammar_dir.is_absolute() or not args.grammar_dir.is_dir()):
        parser.error("--grammar-dir requires an absolute directory")
    if args.checkpoints:
        if not args.duration:
            parser.error("--checkpoints requires --duration")
        args.checkpoints.mkdir()
    cases = list(args.cases or ()) + (list(BOUNDARIES) if args.boundaries else [])
    if not cases:
        cases = list(CASES)
    rows = []
    with args.output.open("x") as log:
        for r in range(args.rounds):
            for case in cases:
                row = trial(case, r + 1, args)
                log.write(json.dumps(row) + "\n")
                log.flush()
                rows.append(row)
                print(r + 1, case, len(row["insert_ns"]), "pairs", row["elapsed_ms"], "ms",
                      row["other_frames"], "extra frames", file=sys.stderr, flush=True)
            cases.reverse()
    summarize(rows)


if __name__ == "__main__":
    main()
