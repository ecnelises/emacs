# SPDX-License-Identifier: GPL-3.0-or-later
"""Drive the native Codex buffer against a deliberately fragmented stdio peer."""
import json
from pathlib import Path
import sys
from tempfile import TemporaryDirectory
import time


def peer():
    tx = sys.stdout.buffer
    thread = 'session-1'
    turn = None

    def write(**obj):
        tx.write((json.dumps(obj, ensure_ascii=False) + '\n').encode())
        tx.flush()

    def notify(method, **params):
        write(method=method, params=dict(threadId=thread, **params))

    def complete(status):
        notify("turn/completed", turn=dict(id=turn, status=status))

    for line in sys.stdin.buffer:
        msg = json.loads(line)
        assert "jsonrpc" not in msg
        with open('received', 'a') as log:
            print(json.dumps(msg), file=log)
        method = msg.get("method")
        args = msg.get("params")
        if method == "initialize":
            assert args["clientInfo"]["name"] == "rev_emacs"
            write(id=msg["id"], result=dict(userAgent='fixture'))
        elif method == "initialized":
            continue
        elif method == "thread/start":
            assert Path(args["cwd"]) == Path.cwd()
            assert args["ephemeral"] and args["sandbox"] == "read-only" and args["approvalPolicy"] == "never"
            policy = "workspaceWrite" if Path("unsafe").exists() else "readOnly"
            write(id=msg["id"], result=dict(thread=dict(id=thread), model="test-model",
                                          sandbox=dict(type=policy, networkAccess=False), approvalPolicy="never"))
        elif method == "turn/start":
            assert args["threadId"] == thread
            text = args["input"][0]["text"]
            if text == 'fail':
                write(id=msg["id"], error=dict(code=-1, message="fixture rejected turn"))
                continue
            if text == 'exit':
                return
            turn = str(msg["id"])
            start = dict(turn=dict(id=turn, status="inProgress", items=[]))
            notify("turn/started", **start)
            write(id=msg["id"], result=start)
            if text == "wait":
                notify("item/agentMessage/delta", turnId=turn, itemId="partial", delta="still working")
                continue
            if text == "background":
                while not Path("continue").exists():
                    time.sleep(.01)
                notify("item/completed", turnId=turn, item=dict(id="bg", type="agentMessage", text="background done"))
                complete("completed")
                continue
            write(method="item/agentMessage/delta", params=dict(threadId="other", turnId=turn,
                                                               itemId="a", delta="unrelated"))
            notify("turn/completed", turn=dict(id="stale", status="completed"))
            notify("item/agentMessage/delta", turnId="stale", itemId="b", delta="irrelevant")
            data = json.dumps(dict(method="item/agentMessage/delta", params=dict(
                threadId=thread, turnId=turn, itemId="m"+turn, delta="stream 你好")), ensure_ascii=False).encode()
            split = data.index("你".encode()) + 1
            tx.write(data[:split])
            tx.flush()
            time.sleep(.08)
            tx.write(data[split:] + b'\r\n')
            write(id=1, method="item/commandExecution/requestApproval", params=dict(threadId=thread, turnId=turn))
            write(id="unknown", method="editor/eval", params={})
        elif method == "turn/interrupt":
            assert args == dict(threadId=thread, turnId=turn)
            complete("interrupted")
            write(id=msg["id"], result={})
        elif msg["id"] == 1:
            assert msg["result"] == {"decision": "decline"}
        else:
            assert msg["id"] == "unknown" and msg["error"]["code"] == -32601
            while not Path("complete").exists():
                time.sleep(.01)
            notify("item/completed", turnId=turn, item=dict(id="m"+turn, type="agentMessage", text="final 你好"))
            complete("completed")


if sys.argv[1:] == ["--peer"]:
    peer()
    sys.exit()

from editor_pty import editor


def mx(command):
    return b"\x1bx" + command.encode() + b"\r"


profile = f'(editor-codex-server! {json.dumps(sys.executable)} {json.dumps(str(Path(__file__).resolve()))} "--peer")'
source = "selected\nDO_NOT_SEND\n"
ready = b"Ready   RET"
with TemporaryDirectory(prefix="Codex buffer ") as tmp:
    root = Path(tmp).resolve()
    doc = root / "demo.txt"
    with editor(doc, source, profile, size=(36, 138)) as (send, check):
        send(mx("codex"), ready)
        send(b"c", b"Codex draft")
        send(b"discard me\x03\x0b", b"Draft discarded")
        send(b"\r", b"Ask Codex")
        data = send(b"question\r", "stream 你好".encode())
        assert b"unrelated" not in data and b"irrelevant" not in data
        (root / 'complete').touch()
        data = send(b"", "final 你好".encode())
        assert b"stream " not in data
        send(b"w", b"Copied last Codex reply")
        send(b"c", b"Codex draft")
        send(b"\x19", "final 你好".encode())
        send(b"\x03\x0b", b"Draft discarded")
        send(b"p", b"Codex turn")
        send(b"q", b"Returned to source")
        send(b"\x1b<\x00\x05" + mx("codex-compose-region"), b"Codex draft")
        send(b"explain\x03\x03", b"Sent to Codex")
        send(b"", "final 你好".encode())
        send(b"\rwait\r", b"still working")
        send(b"\x03\x0b", b"Interrupted")
        send(b"\rfail\r", b"fixture rejected turn")
        send(b"\rbackground\r", b"Sent to Codex")
        send(b"q", b"Returned to source")
        (root / 'continue').touch()
        time.sleep(.35)
        check(b"\x07\x1b<!", "!" + source)
        send(mx("codex"), b"background done")
        send(b"\rexit\r", b"Disconnected")
        send(b"g", ready)
        send(b"q", b"Returned to source")
    msgs = [json.loads(line) for line in (root / 'received').read_text().splitlines()]
    methods = [m.get('method') for m in msgs]
    assert methods[:3] == ['initialize', 'initialized', 'thread/start']
    assert methods.count('initialize') == 2
    prompts = [m['params']['input'][0]['text'] for m in msgs if m.get('method') == 'turn/start']
    assert prompts == ['question', 'explain\n\nselected', 'wait', 'fail', 'background', 'exit'], prompts
    assert "DO_NOT_SEND" not in str(msgs) and 'discard me' not in str(msgs)
    (root / "unsafe").touch()
    with editor(doc, source, profile) as (send, check):
        send(mx("codex"), b"Server did not confirm")
        send(b"\r", b"Codex is not ready")
        send(b"q", b"Returned to source")

# Identical server-assigned thread IDs in distinct directories must not
# allow a cancellation or an answer to cross project boundaries.
with TemporaryDirectory(prefix="Two conversations ") as tmp:
    root = Path(tmp).resolve()
    first, second = root / 'first', root / 'second'
    for directory in (first, second):
        directory.mkdir()
        (directory / '.chez-project').touch()
    second_doc = second / 'b.txt'
    second_doc.write_text('other source')
    with editor(first / 'a.txt', source, profile, companions=(second_doc,), size=(36, 138)) as (send, check):
        send(mx("codex-other-window"), ready)
        send(b"\rwait\r", b"still working")
        send(b"q", b"Returned to source")
        send(b"\x18bb.txt\r", b"other source")
        send(mx("codex"), ready)
        send(b"\rfail\r", b"fixture rejected turn")
        send(b"\x18k", b"Buffer closed")
        send(b"\x18b*Codex: first*\r\x07", b"Interrupted")
        send(b"\x18k", b"Buffer closed")
    for directory, prompt in ((first, 'wait'), (second, 'fail')):
        msgs = [json.loads(line) for line in (directory / 'received').read_text().splitlines()]
        assert [m['params']['input'][0]['text'] for m in msgs if m.get('method') == 'turn/start'] == [prompt]
        assert any(m.get('method') == 'turn/interrupt' for m in msgs) == (directory == first)

with TemporaryDirectory() as tmp:
    with editor(Path(tmp) / 'demo.txt', source, '(editor-codex-server! "no-such-server")') as (send, check):
        send(mx("codex"), b"Cannot find Codex")
        send(b"", b"Disconnected")
        send(b"q", b"Returned to source")
