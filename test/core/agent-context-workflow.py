# SPDX-License-Identifier: GPL-3.0-or-later
"""Exercise the Workbench origin, approved source text and live Scheme bridge."""
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
from pathlib import Path
from tempfile import TemporaryDirectory
import threading

from editor_pty import editor

calls = []
code = "(set-local! 'agent-test 31)\n(+ 30 1)"
result = "read completed"


class Provider(BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def do_POST(self):
        data = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
        messages = data["messages"]
        system, prompt = messages[0]["content"], messages[-1]["content"]
        calls.append((system, prompt, messages))
        reply = dict(choices=[dict(message=dict(content=result))])
        self.send_response(200)
        self.send_header("Content-Type", "application/json")
        self.end_headers()
        self.wfile.write(json.dumps(reply).encode())


home = b"\x03W"
agent = b"\x1bxagent\r"
ask = b"\x1bxagent-ask\r"
ready = b"Ready   RET"
approve = b"Awaiting review"
run = b"\x03\x03"
abort = b"\x03\x0b"
source = "selected line\noutside selection\n"
with ThreadingHTTPServer(("127.0.0.1", 0), Provider) as server, TemporaryDirectory() as tmp:
    threading.Thread(target=server.serve_forever, daemon=True).start()
    file = Path(tmp) / "context-test.scm"
    profile = f"""
    (import (cf extensions))
    (editor-agent-model! '(chat plan execute) 'openai "http://127.0.0.1:{server.server_port}/v1" "local-test" "")
    (define-agent-capability! 'mark-score "Store a test score" 'integer
      (lambda (n) (set-local! 'score n) "Score updated"))
    (define-agent-capability! 'reset-score "Reset the test score"
      (lambda () (set-local! 'score 0) "Score reset"))
    """

    with editor(file, source, profile, size=(56, 160)) as (send, check):
        send(b"unsaved " + home, b"Agent")
        send(b"j", ready)
        send(b"v", b"Local preview")
        send(b"q", b"Back to chat")
        send(b"\rread this\r", b"Type yes")
        send(b"no\r", b"Cancelled")
        assert not calls
        send(b"\rread this\r", b"Type yes")
        send(b"yes\r", b"read completed")
        send(b"", ready)
        system, prompt, _ = calls[-1]
        assert json.loads(prompt) == {"request": "read this", "source": "unsaved " + source}
        assert "unsaved" not in system and "*Workbench*" not in prompt
        assert "context-test.scm" not in system + prompt and "Store a test score" in system
        send(b"t", b"State only")
        send(b"\rno text\r", b"Sent to Agent")
        send(b"", ready)
        assert len(calls[-1][2]) == 2 and calls[-1][1] == "no text"
        send(b"q", b"Returned to source")
        check(b"\x18u", source)

    with editor(file, source, profile, size=(56, 160)) as (send, check):
        send(b"\x1b<\x00\x05" + home, b"Agent")
        send(ask, b"Ask [selection, 13 chars")
        send(b"selection only\r", b"chars of selection")
        send(b"yes\r", b"read completed")
        send(b"", ready)
        assert json.loads(calls[-1][1])["source"] == "selected line"
        assert "outside selection" not in str(calls[-1])

    with editor(file, source, profile, size=(56, 160)) as (send, check):
        send(b"\x1b<\x00\x05\x18nn\x07" + ask, b"Ask [narrowed buffer")
        send(b"narrowed\r", b"Type yes")
        send(b"yes\r", b"read completed")
        send(b"", ready)
        assert json.loads(calls[-1][1])["source"] == "selected line"
        assert "outside selection" not in str(calls[-1])

    with editor(file, "a" * 70000, profile, size=(48, 136)) as (send, check):
        count = len(calls)
        send(ask, b"Select up to 65536")
        assert len(calls) == count

    # Cancelling the question or declining to share leaves focus in source.
    with editor(file, source, profile, size=(56, 160)) as (send, check):
        count = len(calls)
        send(ask, b"Ask [buffer")
        send(b"\x07", b"ancelled")
        send(b"new " + ask, b"Ask [buffer")
        send(b"decline\r", b"Type yes")
        send(b"no\r", b"Cancelled")
        assert len(calls) == count
        send(ask, b"Ask [buffer")
        send(b"read unsaved\r", b"Type yes")
        send(b"yes\r", b"read completed")
        send(b"", ready)
        assert len(calls) == count + 1
        assert json.loads(calls[-1][1]) == {"request": "read unsaved", "source": "new " + source}
        send(b"q", b"Returned to source")
        check(b"\x18u", source)

    direct = profile + "(set-default! 'agent-confirm-send #f)\n(global-set-key! \"C-c I\" 'agent-ask)"
    with editor(file, source, direct, size=(56, 160)) as (send, check):
        count = len(calls)
        send(b"\x03I", b"Ask [buffer")
        send(b"summarize\r", b"read completed")
        send(b"", ready)
        assert json.loads(calls[-1][1]) == {"request": "summarize", "source": source}
        send(b"\ragain\r", b"Sent to Agent")
        send(b"", ready)
        assert len(calls) == count + 2 and json.loads(calls[-1][1])["source"] == source
        send(b"t", b"State only")
        send(ask, b"Ask [buffer")
        send(b"explicit\r", b"Sent to Agent")
        send(b"", ready)
        assert json.loads(calls[-1][1]) == {"request": "explicit", "source": source}
        send(b"q", b"Returned to source")
        send(b"\x1b:(set-local! 'agent-confirm-send 'buffer)\r", b"Evaluated Scheme")
        send(b"\x1b<\x00\x05" + ask, b"Ask [selection")
        send(b"only this\r", b"Sent to Agent")
        send(b"", ready)
        assert json.loads(calls[-1][1]) == {"request": "only this", "source": "selected line"}
        assert "outside selection" not in str(calls[-1])
        send(b"q", b"Returned to source")
        send(b"\x07" + ask, b"Ask [buffer")
        send(b"everything\r", b"Type yes")
        send(b"no\r", b"Cancelled")
        assert len(calls) == count + 4

    # Skipping the source disclosure question must not bypass code review.
    with editor(file, source, direct, size=(56, 160)) as (send, check):
        send(home, b"Agent")
        send(agent, ready)
        send(b"3", b"[3 Agent]")

        def proposal(body, status=approve, keys=b"\rtest\r"):
            global result
            result = json.dumps(body)
            send(b"G", b"Following latest reply")
            send(keys, b"Sent to Agent")
            send(b"", status)

        def action(name, arg):
            return dict(message="Try this", changes={"capability": {"name": name, "argument": arg}})

        draft = dict(message="Review this Scheme", scheme=code)
        for payload in (draft, action("unknown", 1), action("mark-score", True),
                        action("reset-score", "not null")):
            proposal(payload, b"Invalid or unsupported proposal")
            send(b"y", b"No proposal to review")
        proposal(action("mark-score", 17))
        send(b"r", b"Proposal rejected")
        send(b"q", b"Returned to source")
        send(b"\x1b:(buffer-value 'score 0)\r", b"=> 0")
        send(b"\x18o", b"agent-chat")
        proposal(action("mark-score", 42))
        send(b"y", b"Score updated")
        send(b"\x1b:(buffer-value 'score 0)\r", b"=> 42")
        send(b"\x18o", b"agent-chat")
        proposal(action("reset-score", None))
        send(b"y", b"Score reset")
        send(b"\x18o", b"agent-chat")
        proposal(draft, keys=b"screate a setting\r")
        assert "Chez Scheme draft" in calls[-1][0]
        send(b"y", b"Press e to review")
        send(b"e", b"Review Scheme for")
        send(run, b"Run unrestricted Scheme")
        send(b"no\r", b"Draft kept")
        send(abort, b"Scheme draft discarded")
        send(b"q", b"Returned to source")
        send(b"\x1b:(buffer-value 'agent-test 0)\r", b"=> 0")
        send(b"\x18o", b"agent-chat")
        proposal(draft, keys=b"screate a setting\r")
        send(b"e", b"Review Scheme for")
        send(b"\x1b>\r(set-local! 'agent-test 55)\r55" + run, b"Run unrestricted Scheme")
        send(b"yes\r", b"=> 55")
        send(b"\x1b:(buffer-value 'agent-test 0)\r", b"=> 55")
        send(b"\x18o", b"agent-chat")
        proposal(action("mark-score", 99))
        send(b"q", b"Returned to source")
        send(b"""\x1b:(begin (define-agent-capability! 'mark-score "Changed handler" 'integer
             (lambda (n) (set-local! 'score n))) 42)\r""".replace(b"\n", b" "), b"=> 42")
        send(b"\x18o", b"agent-chat")
        send(b"y", b"Source or layout changed")
        send(b"q", b"Returned to source")
        send(b"\x1b:(buffer-value 'score -1)\r", b"=> 0")
        assert file.read_text() == source
    server.shutdown()
