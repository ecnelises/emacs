# SPDX-License-Identifier: GPL-3.0-or-later
"""Runtime state is a projection. Only a reviewed, current proposal may mutate it."""
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
from pathlib import Path
from tempfile import TemporaryDirectory
import threading

from editor_pty import editor

calls = []
proposal = dict(message="Consider these settings", changes={
    "display-line-numbers": "relative", "indent-bars-mode": True, "fill-column": 83})


class Provider(BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def do_POST(self):
        body = self.rfile.read(int(self.headers["Content-Length"]))
        data = json.loads(body)
        assert b"PRIVATE" not in body and b"fixture-key" not in body
        messages = data.get("messages", data.get("input"))
        instructions = data.get("system", data.get("instructions", messages[0]["content"]))
        snap = json.loads(instructions.split("\nSource snapshot\n")[1])
        question = messages[-1]["content"]
        calls.append((data["model"], snap, messages))
        self.send_response(200)
        self.send_header("Content-Type", "application/json")
        self.end_headers()
        if data["model"] == "planner":
            result = dict(content=[dict(type="text", text="Enable relative line numbers")])
        elif data["model"] == "executor":
            changes = {"unsafe": {"eval": "ignored", "fill-column": 30},
                       "wrong": {"indent-bars-mode": 1}, "wide": {"display-line-numbers-width": 99},
                       "mixed": {"window": "split-below", "fill-column": 60},
                       "split": {"window": "split-right"}, "noop": {"fill-column": 70}}
            text = json.dumps(dict(message="Suggestion", changes=changes[question])
                              if question in changes else proposal)
            if question == "duplicate":
                text = '{"message":"duplicate","changes":{"fill-column":50,"fill-column":51}}'
            if question == "extra":
                text = '{"message":"extra","changes":{},"eval":"anything"}'
            part = dict(type="output_text", text=text)
            result = dict(status="completed", output=[dict(type="message", content=[part])])
        else:
            result = dict(choices=[dict(message=dict(content=json.dumps(proposal)))])
        self.wfile.write(json.dumps(result).encode())


resume = b"\x1bxagent\r"
ready = b"Ready   RET"
review = b"Awaiting review"
source = "(define PRIVATE 1)\n"
with ThreadingHTTPServer(("127.0.0.1", 0), Provider) as server, TemporaryDirectory() as tmp:
    threading.Thread(target=server.serve_forever, daemon=True).start()
    url = f"http://127.0.0.1:{server.server_port}/v1"
    file = Path(tmp) / "PRIVATE.scm"
    config = f"""
    (import (cf extensions))
    (set-default! 'display-line-numbers 'absolute)
    (set-default! 'fill-column 70)
    (editor-agent-model! 'chat 'openai "{url}" "reader" "fixture-key")
    (editor-agent-model! 'plan 'anthropic "{url}" "planner" "fixture-key")
    (editor-agent-model! 'execute 'openai-responses "{url}" "executor" "fixture-key")
    """
    with editor(file, source, config, size=(60, 160)) as (send, check):
        send(resume, ready)
        send(b"i", b"display-line-numbers  absolute")
        assert not calls
        send(b"t", b"State only")
        send(b"\rinspect\r", b"Consider these settings")
        send(b"", ready)
        model, state, history = calls[-1]
        assert model == "reader" and state["majorMode"] == "scheme" and state["windows"] == 2
        assert state["settings"]["display-line-numbers"] == "absolute"
        send(b"y", b"No proposal to review")
        send(b"2", b"planner")
        send(b"\rplan\r", b"Enable relative line numbers")
        send(b"", ready)
        assert calls[-1][0] == "planner" and len(calls[-1][2]) == 1
        send(b"d", b"Agent draft")
        assert len(calls) == 2
        send(b"\x03\x03", b"absolute -> relative")
        send(b"", review)
        assert calls[-1][0] == "executor" and len(calls[-1][2]) == 1
        assert "Enable relative" in calls[-1][2][0]["content"]
        send(b"y", b"Applied to PRIVATE.scm")
        send(b"q", b"Returned to source")
        send(b"\x1b:(list (buffer-value 'display-line-numbers) (buffer-value 'indent-bars-mode) (buffer-value 'fill-column))\r",
             b"=> (relative #t 83)")
        send(resume, ready)
        send(b"u", b"Runtime change undone")
        send(b"q", b"Returned to source")
        send(b"\x1b:(list (buffer-value 'display-line-numbers) (local-variable? 'fill-column))\r",
             b"=> (absolute #f)")
        assert file.read_text() == source

        send(resume, ready)
        send(b"1", b"[1 Ask]")
        send(b"\t", b"Plan   PRIVATE.scm")
        send(b"3", b"Agent   PRIVATE.scm")

        def request(question, marker=review):
            send(b"G", b"Following latest reply")
            text = send(b"\r" + question + b"\r", review if marker == review else ready)
            if marker != review:
                assert marker in text, (question, text[-800:])
            assert calls[-1][2][-1]["content"].encode() == question

        for bad in (b"unsafe", b"wrong", b"wide", b"duplicate", b"extra", b"mixed"):
            request(bad, b"Invalid or unsupported proposal")
            send(b"y", b"No proposal to review")
        request(b"noop", b"No runtime changes proposed")
        assert calls[-1][1]["settings"]["fill-column"] == 70
        request(b"reject")
        send(b"r", b"Proposal rejected")
        request(b"stale")
        assert calls[-1][1]["settings"]["display-line-numbers"] == "absolute"
        send(b"q", b"Returned to source")
        send(b"\x1b:(begin (set-local! 'fill-column 58) 123)\r", b"=> 123")
        send(b"\x18o", b"agent-chat")
        send(b"y", b"Source or layout changed")
        request(b"split")
        assert calls[-1][1]["settings"]["fill-column"] == 58
        assert calls[-1][1]["windows"] == 2
        send(b"y", b"Applied to PRIVATE.scm")
        send(b"i", b"windows 3")
        send(b"u", b"Runtime change undone")
        request(b"local")
        assert calls[-1][1]["windows"] == 2
        send(b"y", b"Applied to PRIVATE.scm")
        send(b"u", b"Runtime change undone")
        send(b"q", b"Returned to source")
        send(b"\x1b:(list (buffer-value 'fill-column) (local-variable? 'fill-column))\r", b"=> (58 #t)")
        assert file.read_text() == source
    count = len(calls)
    with editor(file, source, config, size=(50, 152)) as (send, check):
        send(b"\x1b:(list (commandp 'agent) (commandp 'ask-agent) (commandp 'agent-mode))\r",
             b"=> (#t #f #t)")
        send(resume, b"Ask about your buffer")
        send(b"", b"[1 Ask]")
        send(b"\t", b"[2 Plan]")
        send(b"q", b"Returned to source")
        send(resume, b"RET ask")
        send(b"\r", b"Plan [PRIVATE.scm]")
        send(b"\x07", b"ancelled")
        send(b"\x1bxagent-act\r", b"[3 Agent]")
        send(b"q", b"Returned to source")
        send(b"\x03W", b"Workbench")
        send(b"j", b"RET ask")
        send(b"\r", b"Agent [PRIVATE.scm]")
        send(b"\x07", b"ancelled")
        send(b"\x18k", b"Buffer closed")
        send(resume, b"[3 Agent]")
        send(b"1", b"[1 Ask]")
        assert len(calls) == count
    with editor(file, source, "(import (cf extensions)) (global-set-key! \"C-c I\" 'agent)",
                size=(44, 142)) as (send, check):
        send(b"\x03I", b"Disconnected")
        send(b"i", b"display-line-numbers-width")
        assert len(calls) == count
    chat_only = f'''(editor-agent-model! 'chat 'openai "{url}" "reader" "fixture-key")'''
    with editor(file, source, chat_only, size=(48, 150)) as (send, check):
        send(b"\x1bxagent-chat\r", ready)
        send(b"1", b"[1 Ask]")
        send(b"t", b"State only")
        send(b"\rread state\r", b"Consider these settings")
        send(b"", ready)
        send(b"3", b"[3 Agent]")
        send(b"\rchange it\r", review)
        assert calls[-1][0] == "reader" and calls[-1][2][1]["content"] == "read state"
        send(b"1", b"Proposal discarded")
        send(b"y", b"No proposal to review")
    server.shutdown()
