# SPDX-License-Identifier: GPL-3.0-or-later
"""End-to-end test for `revemacs --mcp [WORKSPACE_ROOT]` over stdio JSON-RPC 2.0."""
import json
import os
from pathlib import Path
import subprocess
import sys
from tempfile import TemporaryDirectory

exe = Path(sys.argv[1]).resolve()

with TemporaryDirectory() as tmp:
    root = Path(tmp).resolve()
    a = root / "a.scm"
    b = root / "b.txt"
    orig_a = '(define (greet name)\n  (string-append "hello " name))\n'
    orig_b = "line one\nneedle here\nline three\n"
    a.write_text(orig_a)
    b.write_text(orig_b)
    (root / ".git").mkdir()
    (root / ".git" / "HEAD").write_text("ref: refs/heads/main\n")

    env = dict(os.environ, HOME=str(root), CHEZ_EDITOR_STATE="off",
               XDG_CONFIG_HOME=str(root), PATH="/usr/bin:/bin")
    proc = subprocess.Popen(
        [str(exe), "-Q", "--mcp", str(root)],
        stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
        text=True, env=env,
    )
    next_id = 1

    def rpc(method, params=None):
        global next_id
        rid = next_id
        next_id += 1
        msg = {"jsonrpc": "2.0", "id": rid, "method": method}
        if params is not None:
            msg["params"] = params
        proc.stdin.write(json.dumps(msg) + "\n")
        proc.stdin.flush()
        line = proc.stdout.readline()
        assert line, f"EOF waiting for {method}; stderr={proc.stderr.read()}"
        resp = json.loads(line)
        assert resp["id"] == rid, resp
        return resp

    def call_tool(name, arguments=None):
        resp = rpc("tools/call", {"name": name, "arguments": arguments or {}})
        res = resp["result"]
        text = res["content"][0]["text"]
        return res["isError"], (text if res["isError"] else json.loads(text))

    try:
        init = rpc("initialize", {"protocolVersion": "2024-11-05", "capabilities": {}, "clientInfo": {"name": "test", "version": "0"}})
        assert init["result"]["serverInfo"]["name"] == "rev-emacs"
        proc.stdin.write(json.dumps({"jsonrpc": "2.0", "method": "notifications/initialized"}) + "\n")
        proc.stdin.flush()
        assert rpc("ping")["result"] == {}

        tools = rpc("tools/list")["result"]["tools"]
        names = {t["name"] for t in tools}
        assert {"list_buffers", "read_document", "list_symbols", "search_project",
                "apply_edits", "prepare_proposal", "undo_transaction", "eval_scheme"} <= names, names

        err, ra = call_tool("read_document", {"path": "a.scm"})
        assert not err and ra["text"] == orig_a and ra["mode"] == "scheme", ra
        err, rb = call_tool("read_document", {"path": "b.txt"})
        assert not err and rb["text"] == orig_b, rb
        changes = [{"author": source, "start": 0, "end": 4, "text": value}
                   for source, value in (("first", "ONE"), ("second", "TWO"))]
        args = {"path": "b.txt", "expected_revision": rb["revision"], "edits": changes}
        err, proposal = call_tool("prepare_proposal", args)
        assert not err and proposal["files"] == [
            {**args, "path": str(b.resolve()), "base_text": orig_b}], proposal
        err, reason = call_tool("prepare_proposal", {**args, "expected_revision": "stale"})
        assert err and "expected_revision" in reason, reason
        err, reason = call_tool("prepare_proposal", {**args, "edits": [changes[0], changes[0]]})
        assert err and "same author" in reason, reason
        assert call_tool("read_document", {"path": "b.txt"}) == (False, rb)

        err, syms = call_tool("list_symbols", {"path": "a.scm"})
        assert not err and any(s["name"] == "greet" for s in syms["symbols"]), syms

        err, srch = call_tool("search_project", {"query": "needle"})
        assert not err and len(srch["matches"]) == 1 and srch["matches"][0]["path"] == "b.txt", srch
        err, rsrch = call_tool("search_project", {"query": "line [a-z]+", "regexp": True})
        assert not err and len(rsrch["matches"]) == 2, rsrch

        # Offsets count scalars. An empty first line still resets the column.
        source = "\n查找😀\r\n#;(define skip 0)\r\n(define α 1) (define β 2)\r\n(define γ 3)"
        (root / "positions.scm").write_bytes(source.encode())
        err, lines = call_tool("read_document", {"path": "positions.scm", "end_line": 2})
        assert not err and lines["total_lines"] == 5 and lines["text"] == "\n查找😀\r\n", lines
        err, lines = call_tool("read_document", {"path": "positions.scm", "start_line": 5})
        assert not err and lines["text"] == "(define γ 3)", lines
        err, lines = call_tool("read_document", {"path": "positions.scm", "start_line": 5, "end_line": 4})
        assert err and "end_line" in lines, lines
        err, defs = call_tool("list_symbols", {"path": "positions.scm"})
        assert not err and defs["symbols"] == [
            {"name": name, "line": line, "offset": source.index(name)}
            for name, line in (("α", 4), ("β", 4), ("γ", 5))
        ], defs
        err, hits = call_tool("search_project", {"query": "查找"})
        assert not err and hits["matches"] == [
            {"path": "positions.scm", "line": 2, "column": 1, "snippet": "查找😀"}], hits
        (root / "long.txt").write_text("首😀\n" + "x" * 10000 + "目标" * 3 + "y" * 8000)
        err, hits = call_tool("search_project", {"query": "目标", "max_results": 2})
        assert not err and [h["column"] for h in hits["matches"]] == [10001, 10003], hits
        for hit in hits["matches"]:
            assert len(hit["snippet"]) == 240 and hit["line"] == 2 and "目标" in hit["snippet"]
            assert hit["snippet"].startswith("…") and hit["snippet"].endswith("…")

        # Atomic multi-file edit (including two disjoint edits in b.txt) with save: true.
        err, applied = call_tool("apply_edits", {
            "save": True,
            "edits": [
                {"path": "a.scm", "expected_revision": ra["revision"],
                 "start": orig_a.index("hello"), "end": orig_a.index("hello") + 5, "text": "hi"},
                {"path": "b.txt", "expected_revision": rb["revision"],
                 "start": orig_b.index("three"), "end": orig_b.index("three") + 5, "text": "THREE"},
                {"path": "b.txt", "expected_revision": rb["revision"],
                 "start": orig_b.index("needle"), "end": orig_b.index("needle") + 6, "text": "FOUND"},
            ],
        })
        assert not err and applied["applied"] == 3 and applied["saved"] is True, applied
        assert "hi " in a.read_text() and "FOUND here" in b.read_text() and "THREE" in b.read_text()

        # Stale revision on second file rejects ENTIRE transaction.
        new_rev_a = next(f["revision"] for f in applied["files"] if f["path"] == "a.scm")
        err, bad = call_tool("apply_edits", {
            "save": True,
            "edits": [
                {"path": "a.scm", "expected_revision": new_rev_a, "start": 0, "end": 0, "text": ";; BAD\n"},
                {"path": "b.txt", "expected_revision": rb["revision"], "start": 0, "end": 0, "text": "BAD\n"},
            ],
        })
        assert err and "Revision mismatch" in bad, bad
        assert ";; BAD" not in a.read_text() and "BAD\n" not in b.read_text()

        # Path traversal and .git metadata are refused.
        for forbidden in ("../escape.txt", ".git/HEAD"):
            err, msg = call_tool("read_document", {"path": forbidden})
            assert err, (forbidden, msg)

        # Atomic one-step undo restores both files on disk.
        err, undone = call_tool("undo_transaction", {"save": True})
        assert not err and undone["undone"] is True, undone
        assert a.read_text() == orig_a, a.read_text()
        assert b.read_text() == orig_b, b.read_text()

        # Sandboxed, budgeted Scheme evaluation.
        err, ev = call_tool("eval_scheme", {"expression": "(+ 1 2 3)"})
        assert not err and ev["result"] == "6", ev
        err, tout = call_tool("eval_scheme", {"expression": "(let loop () (loop))"})
        assert err and "budget" in tout.lower(), tout
        err, blocked = call_tool("eval_scheme", {"expression": '(delete-file "a.scm")'})
        assert err and a.exists(), blocked

        proc.stdin.close()
        assert proc.wait(timeout=5) == 0
    finally:
        if proc.poll() is None:
            proc.kill()

print("MCP server workflow passed")
