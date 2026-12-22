# SPDX-License-Identifier: GPL-3.0-or-later
"""A child interpreter for explicitly confirmed Python blocks."""
import ast
from contextlib import redirect_stdout
import json
import os
import sys
import textwrap


def evaluate_last(source):
    tree = ast.parse(source, "<org>")
    last = tree.body.pop().value if tree.body and isinstance(tree.body[-1], ast.Expr) else None
    exec(compile(tree, "<org>", "exec"), scope)
    return eval(compile(ast.Expression(last), "<org>", "eval"), scope) if last else None


def run(source, variables, value, persistent):
    scope.update(variables)
    if not value:
        exec(compile(source, "<org>", "exec"), scope)
        return
    with open(os.devnull, "w") as sink, redirect_stdout(sink):
        if persistent:
            result = evaluate_last(source)
        else:
            wrapper = "def __org_block__():\n" + textwrap.indent(source, "    ") + "\n    pass\n"
            exec(compile(wrapper, "<org>", "exec"), scope)
            result = scope["__org_block__"]()
    if isinstance(result, (list, tuple)):
        print(json.dumps(result, ensure_ascii=False, allow_nan=False, default=str))
    else:
        print(str(result))


scope = {"__name__": "__main__"}
requests = sys.stdin
persistent = "session" in sys.argv[1:]
with open(os.devnull) as empty:
    sys.stdin = empty
    for request in requests:
        item = json.loads(request)
        if persistent and item.get("interactive"):
            try:
                result = evaluate_last(item["body"])
                if result is not None:
                    scope["_"] = result
                    print(repr(result))
            except Exception as exc:
                print(f"{type(exc).__name__}: {exc}")
        else:
            run(item["body"], item["vars"], item["value"], persistent)
        if not persistent:
            break
        sys.stdout.write("\0")
        sys.stdout.flush()
