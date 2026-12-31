# SPDX-License-Identifier: GPL-3.0-or-later
"""Exercise the actual provider transports through a private loopback fixture."""
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
from pathlib import Path
from tempfile import TemporaryDirectory
import threading
import time

from editor_pty import editor, undo

calls = []
key = 'local-fixture-token'
answer = 'first 你好\n\n~~~python\nprint("ok")\n~~~'


class Model(BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def do_POST(self):
        payload = self.rfile.read(int(self.headers['Content-Length']))
        data = json.loads(payload)
        calls.append((self.path, self.headers, data))
        assert key.encode() not in payload
        assert b"PRIVATE" not in payload
        if data["stream"]:
            messages = data.get("messages", data.get("input"))
            question = messages[-1]["content"]
            if question in ("reject", "redirect"):
                self.send_response(401 if question == "reject" else 307)
                self.send_header("Location", "/should-not-connect")
                self.end_headers()
                self.wfile.write(key.encode())
                return
            self.send_response(200)
            self.send_header("Content-Type", "text/event-stream; charset=utf-8")
            self.end_headers()

            def event(obj):
                data = obj if isinstance(obj, str) else json.dumps(obj, ensure_ascii=False)
                self.wfile.write(b'data: ' + data.encode() + b'\r\n\r\n')
                self.wfile.flush()

            result = answer if question == "hello" else "next response"
            if self.path.endswith("/messages"):
                event(dict(type="content_block_delta", delta=dict(type="text_delta", text=result)))
                event(dict(type="message_stop"))
            elif self.path.endswith("/responses"):
                event(dict(type="response.output_text.delta", delta=result))
                event(dict(type="response.completed"))
            else:
                if question == "wait":
                    event(dict(choices=[dict(delta=dict(content="pending reply"))]))
                    time.sleep(2)
                    return
                event(dict(choices=[dict(delta=dict(content=result))]))
                if question != "incomplete":
                    event("[DONE]")
            return
        if self.path.endswith("/messages"):
            result = dict(content=[dict(type="text", text=json.dumps(dict(plan="Uppercase")))])
        elif self.path.endswith("/responses"):
            part = dict(type="output_text", text=json.dumps(dict(replacement="ONE")))
            result = dict(status="completed", output=[dict(type="message", content=[part])])
        else:
            result = dict(choices=[dict(message=dict(content=json.dumps(dict(replacement="ONE"))))])
        self.send_response(200)
        self.send_header("Content-Type", "application/json")
        self.end_headers()
        self.wfile.write(json.dumps(result).encode())


chat = b"\x1bxagent-chat\r"
ready = b"Ready   RET"
start = b"\x1bxagent-mode\r\x1b<\x00\x05\x1bxagent-plan-region\r"
source = "one\nPRIVATE\n"
with ThreadingHTTPServer(("127.0.0.1", 0), Model) as server, TemporaryDirectory() as tmp:
    threading.Thread(target=server.serve_forever, daemon=True).start()
    root = f"http://127.0.0.1:{server.server_port}/v1"
    file = Path(tmp) / "example.txt"

    def profile(role, style, suffix=""):
        return f'''(editor-agent-model! '{role} '{style} "{root}{suffix}" "fixture-{role}"
                     (lambda () (getenv "REV_TEST_KEY")))\n'''

    for style, path in (("anthropic", "/messages"), ("openai-responses", "/responses"), ("openai", "/chat/completions")):
        with editor(file, source, profile("chat", style), REV_TEST_KEY=key, size=(42, 150)) as (send, check):
            send(chat, ready)
            send(b"?", b"Chat keys")
            send(b"q", b"Back to chat")
            send(b"\rhello\r", "first 你好".encode())
            send(b"", ready)
            route, headers, data = calls[-1]
            assert route == "/v1" + path and data["model"] == "fixture-chat"
            if style == "anthropic":
                assert headers["x-api-key"] == key and headers["anthropic-version"] == "2023-06-01"
                assert "Authorization" not in headers and data["max_tokens"] > 0
            else:
                assert headers["Authorization"] == "Bearer " + key and "x-api-key" not in headers
            send(b"W", b"Copied code block")
            send(b"c", b"Agent draft")
            send(b"\x19", b'print("ok")')
            send(b"\x03\x0b", b"Draft discarded")
            send(b"G", b"Following latest reply")
            if style == "openai":
                send(b"\rwait\r", b"pending reply")
                send(b"\x03\x0b", b"Interrupted")
                send(b"\rincomplete\r", b"Stream closed before completion")
                for prompt, status in ((b"redirect", b"HTTP 307"), (b"reject", b"HTTP 401")):
                    count = len(calls)
                    data = send(b"\r" + prompt + b"\r", status)
                    assert key.encode() not in data and len(calls) == count + 1
            send(b"\ragain\r", b"next response")
            send(b"", ready)
            data = calls[-1][2]
            assert data.get("input", data.get("messages")) == [
                dict(role="user", content="hello"), dict(role="assistant", content=answer),
                dict(role="user", content="again")], data
            send(b"q", b"Returned to source")

    for style in ("openai", "openai-responses"):
        config = profile("plan", "anthropic", "/messages") + profile("execute", style)
        with editor(file, source, config, REV_TEST_KEY=key) as (send, check):
            send(start, b"Write a plan")
            send(b"goal\x03\x10yes\r", b"Review or edit the plan")
            assert "system" in calls[-1][2] and calls[-1][2]["model"] == "fixture-plan"
            send(b"\x03\x03yes\r", b"Review proposal")
            data = calls[-1][2]
            assert "Uppercase" in str(data) and data["model"] == "fixture-execute"
            send(b"\x03\x03", b"Applied 1/1 hunks")
            assert file.read_text() == source
            check(b"", "ONE\nPRIVATE\n")
            check(undo, source)
    count = len(calls)
    with editor(file, source, profile("chat", "openai")) as (send, check):
        send(chat, ready)
        send(b"\rhello\r", b"Missing or invalid API key")
        assert len(calls) == count
    server.shutdown()
