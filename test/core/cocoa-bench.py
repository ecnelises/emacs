# SPDX-License-Identifier: GPL-3.0-or-later
"""Replay text edits in isolated Cocoa sessions. All event timings are ns.

A post starts at NSApp, after creating a synthetic event. Only a nonzero
Metal presentedTime is display feedback. AppKit stops at drawRect.
"""
import argparse
import collections
import json
import math
import os
from pathlib import Path
import subprocess
from tempfile import TemporaryDirectory


FIXTURES = {
    "blank": ("txt", ""),
    "cpp": ("cpp", "int value = 42;\n" * 1536),
    "scheme": ("scm", "(define (f x) (+ x 1))\n" * 1536),
    "large-cpp": ("cpp", "int value = 42;\n" * 100000),
    "large-scheme": ("scm", "(define (f x) (+ x 1))\n" * 100000),
    "long": ("txt", "x" * 1048576),
    "org": ("org", "Notes\n" + "* TODO 计划 😀\n正文\n" * 10000),
}
LEVELS = ("control", "frames", "full")
PROFILES = ("default", "minimal", "no-syntax", "no-completion", "hooks")
MINIMAL = """
(import (chezscheme) (cf hooks) (cf profile) (cf peer) (cf extensions))
(editor-display! 'light 'code #t "IBM Plex Mono" 17 "PingFang SC")
(editor-mode! 'cpp '(".cpp") "//" 2)
(editor-mode! 'scheme '(".scm") ";;" 2)
(editor-mode! 'org '(".org") "#" 2)
(set-default! 'syntax-highlighting #f)
(profile-serve (editor-commands "C-c ," values '()))
"""
TIMING = """
(import (cf timing))
(let ((mark (foreign-procedure "cf_input_phase" (string unsigned-64 unsigned-64 unsigned-64) void)))
  (install-input-timer!
    (lambda (name)
      (if (or (string=? name "enter") (string=? name "done"))
          (let* ((s (statistics)) (t (sstats-gc-real s)))
            (mark name (sstats-bytes s) (sstats-gc-count s)
                  (+ (* 1000000000 (time-second t)) (time-nanosecond t))))
          (mark name 0 0 0)))))
"""


def profile_text(share, profile, level, pairs, period, renderer):
    src = MINIMAL if profile == "minimal" else (share / "init.scm").read_text()
    if profile == "no-syntax":
        src += "\n(import (cf extensions)) (set-default! 'syntax-highlighting #f)"
    if profile == "no-completion":
        src += "\n(automatic-completion! #f)"
    if profile == "hooks":
        src += """
(command-hook! 'before-command (lambda (name path point) #f))
(command-hook! 'after-command (lambda (name path point) #f))
"""
    src += '\n(load-shared-object (getenv "CF_INPUT_PROBE"))\n'
    if level == "full":
        src += TIMING
    return src + f"""
((foreign-procedure "cf_input_test" (int double int int) void)
 {pairs} {period} {LEVELS.index(level)} {int(renderer == "metal")})
"""


def classify(row, renderer, level):
    if row["change"] <= 0:
        raise ValueError("missing text change")
    if level == "control":
        return "unmeasured"
    if not 0 < row["dequeue"] <= row["change"]:
        raise ValueError("unexpected event order")
    if level == "full":
        if not row["dequeue"] <= row["enter"] <= row["dispatched"] <= row["done"]:
            raise ValueError("unexpected Scheme dispatch order")
        if row["bytes"] > 2**60:
            raise ValueError("invalid allocation counter")
    if "draw" not in row:
        return "no_draw"
    if row["draw"] < row["change"]:
        raise ValueError("frame preceded edit")
    if renderer == "appkit":
        if row.get("appkit_draw", 0) < row["draw"] or "presented" in row:
            raise ValueError("unexpected AppKit trace")
        return "appkit_draw"
    if "appkit_draw" in row or row.get("offered", 0) < row["draw"]:
        raise ValueError("unexpected Metal trace")
    if "failed" in row:
        raise ValueError("failed Metal command")
    for event in ("coalesced", "retired"):
        if event in row:
            if "commit" in row:
                raise ValueError("retired frame was submitted")
            return event
    if "commit" not in row:
        return "not_submitted"
    if "presented" not in row:
        return "no_feedback"
    if not row["presented"]:
        return "zero_timestamp"
    if not row["offered"] <= row["commit"] <= row["presented"]:
        raise ValueError("unexpected presentation order")
    return "presented"


def run(args, case, profile, level, renderer, trial):
    suffix, text = FIXTURES[case]
    with TemporaryDirectory() as directory:
        home = Path(directory)
        document = home / ("input." + suffix)
        document.write_bytes(text.encode())
        init = home / "profile.scm"
        pairs = args.pairs + args.warmup
        init.write_text(profile_text(args.share, profile, level, pairs, args.period_ms, renderer))
        env = {key: value for key, value in os.environ.items()
               if not key.startswith(("CHEZ_", "CF_UI_", "MTL_", "METAL_", "EMACS_", "XDG_"))}
        env.update(HOME=directory, XDG_CONFIG_HOME=directory, CHEZ_EDITOR_STATE="off",
                   CHEZ_EDITOR_TEST_BACKGROUND="1", CF_INPUT_PROBE=str(args.probe.resolve()),
                   EMACS_COCOA_METAL=renderer, CF_INPUT_DOCUMENT=str(document))
        env.pop("CF_INPUT_VISIBLE", None)
        if args.visible:
            env["CF_INPUT_VISIBLE"] = "1"
        proc = subprocess.run([args.editor.resolve(), "--gui", f"--scheme-init={init}", document],
                              env=env, cwd=home, text=True, capture_output=True,
                              timeout=45 + pairs * (0.12 + args.period_ms / 500))
        if proc.returncode or document.read_bytes() != text.encode():
            raise RuntimeError(f"editor failed or changed fixture ({proc.returncode})\n{proc.stderr[-1200:]}")
        values = [json.loads(line[6:]) for line in proc.stdout.splitlines() if line.startswith("INPUT ")]
        if len(values) != 1 + pairs * 2:
            raise ValueError(f"incomplete results for {case} {renderer}\n{proc.stderr[-1200:]}")
        settings, rows = values[0], values[1:]
        session = dict(case=case, profile=profile, level=level, renderer=renderer, trial=trial,
                       period_ms=args.period_ms, warmup=args.warmup, pairs=args.pairs,
                       settings=settings, inputs=rows)
        validate(session, args.require_presentation)
        return session


def validate(session, require_presentation):
    renderer, level = session["renderer"], session["level"]
    rows, warmup = session["inputs"], session["warmup"]
    if (session["case"] not in FIXTURES or session["profile"] not in PROFILES or level not in LEVELS
            or renderer not in ("metal", "appkit") or session["settings"]["metal"] != (renderer == "metal")):
        raise ValueError("unknown fixture, profile, instrumentation level or renderer mismatch")
    pairs = session.get("pairs", len(rows) // 2 - warmup)
    if warmup < 0 or pairs < 1 or len(rows) != (pairs + warmup) * 2:
        raise ValueError("incomplete input pairs")
    for i, row in enumerate(rows):
        if row["id"] != i or (i and row["post_ns"] <= rows[i - 1]["post_ns"]):
            raise ValueError("unexpected input ID or posting order")
        result = classify(row, renderer, level)
        if row.setdefault("result", result) != result:
            raise ValueError("recorded outcome disagrees with frame timings")
    if level != "control" and not any("draw" in row for row in rows):
        raise ValueError("no observed frame in this session")
    if (require_presentation and renderer == "metal" and level != "control"
            and not any(row["result"] == "presented" for row in rows[2 * warmup:])):
        raise ValueError("no Metal presentation feedback after warmup")


def stats(values):
    values = sorted(values)
    if not values:
        return None
    return dict(n=len(values),
                p50_p95_p99_ms=[round(values[math.ceil(len(values) * q / 100) - 1] / 1e6, 4)
                                for q in (50, 95, 99)],
                over_16_33_100_ms=[sum(v > limit * 1000000 for v in values) for limit in (16, 33, 100)])


def summarize(group):
    milestones = ("dequeue", "change", "enter", "dispatched", "done", "draw", "appkit_draw",
                  "offered", "commit", "gpu_start", "gpu_end", "presented")
    results = {"rounds": len(group),
               "visible_at_end": sum(run["settings"]["visible"] for run in group),
               "asleep_at_end": sum(run["settings"]["asleep"] for run in group)}
    if all("profile_to_view_ns" in run["settings"] for run in group):
        results["profile_to_view"] = stats(run["settings"]["profile_to_view_ns"] for run in group)
    for i, action in enumerate(("insert", "delete")):
        rows = [row for run in group for row in run["inputs"][2 * run["warmup"] + i::2]]
        times = {key: stats(row[key] for row in rows if row.get(key, 0) > 0)
                 for key in milestones if any(key in row for row in rows)}
        if group[0]["level"] == "full":
            for key in ("hook_ns", "syntax_ns", "attributes_ns", "layout_ns"):
                times[key[:-3]] = stats(row[key] for row in rows)
            times["before_scheme"] = stats(row["enter"] - row["dequeue"] for row in rows)
            times["scheme"] = stats(row["done"] - row["enter"] for row in rows)
            times["bytes_per_input"] = round(sum(row["bytes"] for row in rows) / len(rows))
            for key in ("gc", "gc_ns", "hooks", "styles"):
                times[key] = sum(row[key] for row in rows)
        times["outcomes"] = dict(collections.Counter(row["result"] for row in rows))
        results[action] = times
    return results


def report(results):
    for spec, group in results.items():
        summary = dict(zip(("case", "profile", "level", "renderer"), spec))
        summary.update(summarize(group))
        print(json.dumps(summary))


def replay(path, require_presentation):
    groups = collections.defaultdict(list)
    with path.open() as fp:
        for line in fp:
            run = json.loads(line)
            validate(run, require_presentation)
            spec = tuple(run[key] for key in ("case", "profile", "level", "renderer"))
            group = groups[spec]
            if run["trial"] != len(group) + 1:
                raise ValueError("duplicate or missing round")
            if group and (run["period_ms"] != group[0]["period_ms"] or run["warmup"] != group[0]["warmup"]
                          or len(run["inputs"]) != len(group[0]["inputs"])):
                raise ValueError("cannot pool sessions with different pacing or sample counts")
            if group and any(run["settings"][k] != group[0]["settings"][k]
                             for k in ("scale", "max_hz", "width", "height", "point_size")):
                raise ValueError("cannot pool different display or font settings")
            group.append(run)
    if not groups:
        raise ValueError("no completed sessions")
    report(groups)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    for path in ("editor", "probe", "share"):
        parser.add_argument(path, type=Path, nargs="?")
    parser.add_argument("--summarize", type=Path, help="validate and summarize saved JSONL without starting Cocoa")
    parser.add_argument("--rounds", type=int)
    parser.add_argument("--pairs", type=int)
    parser.add_argument("--warmup", type=int)
    parser.add_argument("--period-ms", type=float)
    parser.add_argument("--visible", action="store_true",
                        help="order the nonactivating test window in front for Metal feedback")
    parser.add_argument("--require-presentation", action="store_true",
                        help="fail on a Metal run with no measured presentations after warmup")
    parser.add_argument("--case", choices=FIXTURES, action="append")
    parser.add_argument("--renderer", choices=["metal", "appkit"], action="append")
    parser.add_argument("--level", choices=LEVELS, action="append")
    parser.add_argument("--profile", choices=PROFILES, action="append")
    parser.add_argument("--output", type=Path, help="new JSONL file including warmups")
    args = parser.parse_args()
    if args.summarize:
        if args.visible or any(value is not None for key, value in vars(args).items()
                               if key not in ("summarize", "require_presentation", "visible")):
            parser.error("use --summarize on its own or with --require-presentation")
        try:
            replay(args.summarize, args.require_presentation)
        except (ValueError, KeyError, OSError, TypeError) as e:
            parser.error(str(e))
        return
    if not (args.editor and args.probe and args.share):
        parser.error("supply EDITOR PROBE SHARE to start a run")
    for key, default in (("rounds", 5), ("pairs", 200), ("warmup", 6), ("period_ms", 25.0)):
        if getattr(args, key) is None:
            setattr(args, key, default)
    if not (1 <= args.rounds and 1 <= args.pairs and 0 <= args.warmup
            and args.pairs + args.warmup <= 50000 and 0 <= args.period_ms <= 2000):
        parser.error("invalid sample count or period")
    cases = [(case, profile, level, renderer) for case in args.case or ["cpp"]
             for profile in args.profile or ["default"] for level in args.level or ["full"]
             for renderer in args.renderer or ["metal", "appkit"]]
    results = collections.defaultdict(list)
    with (args.output or Path(os.devnull)).open("x" if args.output else "w") as fp:
        for trial in range(args.rounds):
            for spec in cases:
                result = run(args, *spec, trial + 1)
                results[spec].append(result)
                print(json.dumps(result), file=fp, flush=True)
            cases.reverse()
    report(results)


if __name__ == "__main__":
    main()
