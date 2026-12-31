# SPDX-License-Identifier: GPL-3.0-or-later
"""Region-only proposals with two independent, model-free adapters."""
import json
from pathlib import Path
import sys
from tempfile import TemporaryDirectory
import time

if sys.argv[1:] in (["plan"], ["execute"]):
    msg = json.load(sys.stdin)
    with open("input.jsonl", "a") as out:
        print(json.dumps(msg), file=out)
    assert msg["stage"] == sys.argv[1]
    if msg["stage"] == "plan":
        print(json.dumps(dict(plan="Uppercase")))
    elif msg["plan"] == "override":
        print(json.dumps(dict(replacement="bad", path="other.txt")))
    else:
        if msg["plan"] == "wait":
            while not Path("release").exists():
                time.sleep(.01)
        print(json.dumps(dict(replacement=msg["context"]["text"].upper())))
    sys.exit()

from editor_pty import editor, undo

mode = b"\x1bxagent-mode\r"
start = b"\x07\x1b<\x00\x05\x1bxagent-plan-region\r"
preview, plan, execute, abort = b"\x03\x16", b"\x03\x10", b"\x03\x03", b"\x03\x0b"
yes = b"yes\r"
profile = '\n'.join(f"""(editor-agent-tool! '{stage} {json.dumps(sys.executable)}
                        {json.dumps(str(Path(__file__).resolve()))} "{stage}")""" for stage in ("plan", "execute"))
source = "one例\nkeep private\n"

with TemporaryDirectory(prefix="Agent region ") as tmp:
    root = Path(tmp).resolve()
    doc, log = root / "example.txt", root / "input.jsonl"
    with editor(doc, source) as (send, check):
        send(start, b"Enable agent-mode")
        send(mode, b"Agent mode on")
        send(start, b"Write a plan")
        send(b"goal" + preview, b"Region context")
        send(b"q", b"Back to plan")
        send(plan, b"Configure (editor-agent-tool!")
        send(abort, b"Plan discarded")
        send(mode, b"Agent mode off")
        assert not log.exists()

    with editor(doc, source, profile) as (send, check):
        send(mode + start, b"Write a plan")
        send(b"goal" + plan + b"no\r", b"Cancelled")
        assert not log.exists()
        send(plan + yes, b"Review or edit the plan")
        send(b" please" + execute + yes, b"Review proposal")
        messages = list(map(json.loads, log.read_text().splitlines()))
        context = dict(mode="text", text="one例", point=4, modified=False)
        assert messages == [dict(stage="plan", context=context, instruction="goal"),
                            dict(stage="execute", context=context, plan="Uppercase please")], messages
        assert doc.read_text() == source
        send(execute, b"Applied 1/1 hunks")
        assert doc.read_text() == source
        check(b"", "ONE例\nkeep private\n")
        check(undo, source)
        send(start + b"override" + execute + yes, b"Expected only a replacement")
        send(abort, b"Plan discarded")
        assert not (root / "other.txt").exists()
        send(start + b"wait" + execute + yes, b"Agent proposal running")
        doc.write_text("edited externally\n")
        (root / "release").touch()
        send(b"", b"Source changed or plan revoked")
        send(abort, b"Plan discarded")
        assert doc.read_text() == "edited externally\n"

    with editor(doc, source, profile) as (send, check):
        send(mode + start, b"Write a plan")
        send(b"\x18bexample.txt\r" + mode, b"Agent mode off")
        send(mode, b"Agent mode on")
        send(b"\x18b*Agent Plan*\r" + preview, b"Source changed or plan revoked")
        send(abort, b"Plan discarded")

    # Work on an unsaved selection. A delayed response loses authority
    # if the instruction changes, even when the source stays untouched.
    (root / "release").unlink()
    with editor(doc, source, profile) as (send, check):
        send(mode + b"live " + start, b"Write a plan")
        send(b"wait" + execute + yes, b"Agent proposal running")
        send(b" more", b"wait more")
        (root / "release").touch()
        send(b"", b"Stale result discarded")
        assert doc.read_text() == source
        send(execute + yes, b"Review proposal")
        context = json.loads(log.read_text().splitlines()[-1])["context"]
        assert context == dict(mode="text", text="live one例", point=9, modified=True), context
        send(b"q", b"Proposal cancelled")
        check(b"", "live " + source)
