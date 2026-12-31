# SPDX-License-Identifier: GPL-3.0-or-later
"""One text request. No SDK, tools, ambient auth, redirects or retries.

The profile sends credentials through stdin. Emit only text events or a
fixed diagnostic, never exception details, response headers or error bodies.
"""
import http.client
import json
import sys
from urllib.parse import urlsplit

LIMIT = 4 * 1024 * 1024
ROUTES = {"openai": "/chat/completions", "openai-responses": "/responses", "anthropic": "/messages"}
INSTRUCTIONS = {
    "plan": 'Plan the requested change to the selection. Return only a JSON object with one string field "plan".',
    "execute": 'Apply the plan to the selected text. Return only a JSON object with one string field '
               '"replacement" containing the exact new selection, including intended whitespace.',
}


class Failure(Exception):
    pass


def emit(**obj):
    sys.stdout.buffer.write(json.dumps(obj, ensure_ascii=False).encode() + b'\n')
    sys.stdout.buffer.flush()


def request(req):
    style, model, key = req["style"], req["model"], req["key"]
    url = urlsplit(req["endpoint"])
    if (not url.hostname or url.username is not None or url.query or url.fragment
            or (url.scheme != "https" and not (url.scheme == "http" and url.hostname in
                                              ("localhost", "127.0.0.1", "::1")))):
        raise Failure("Use HTTPS or loopback HTTP without credentials, query or fragment")
    base = url.path.rstrip("/") or "/v1"
    path = base if base.endswith(ROUTES[style]) else base + ROUTES[style]
    transport = http.client.HTTPSConnection if url.scheme == "https" else http.client.HTTPConnection
    conn = transport(url.hostname, url.port, timeout=90)
    chat = req["stage"] == "chat"
    headers = {"Content-Type": "application/json", "Accept": "text/event-stream" if chat else "application/json"}
    system = req.get("instructions") if chat else INSTRUCTIONS.get(req["stage"])
    messages = req["messages"] if chat else [{"role": "user", "content": json.dumps(req["payload"], ensure_ascii=False)}]
    data = dict(model=model, stream=chat)
    if style == "anthropic":
        headers["anthropic-version"] = "2023-06-01"
        if key:
            headers["x-api-key"] = key
        data.update(max_tokens=8192, messages=messages)
        if system:
            data["system"] = system
    else:
        if key:
            headers["Authorization"] = "Bearer " + key
        if style == "openai-responses":
            data.update(input=messages, store=False)
            if system:
                data["instructions"] = system
        else:
            data["messages"] = ([dict(role="system", content=system)] if system else []) + messages
    try:
        conn.request("POST", path, json.dumps(data, ensure_ascii=False).encode(), headers)
        with conn.getresponse() as res:
            if res.status != 200:
                raise Failure("HTTP %d. Check the endpoint, model, key and quota" % res.status)
            if chat and res.headers.get_content_type() == "text/event-stream":
                return streaming(res, style)
            raw = res.read(LIMIT + 1)
            if len(raw) > LIMIT:
                raise Failure("Response too large")
            return complete(json.loads(raw), style)
    finally:
        conn.close()


def complete(data, style):
    if data.get("error"):
        raise Failure("Provider returned an error")
    if style == "anthropic":
        if data.get("stop_reason") in ("max_tokens", "refusal", "tool_use"):
            raise Failure("No complete text response")
        return "".join(part["text"] for part in data["content"] if part["type"] == "text")
    if style == "openai-responses":
        if data.get("status") != "completed":
            raise Failure("Incomplete response")
        return "".join(p["text"] for m in data["output"] if m["type"] == "message"
                       for p in m["content"] if p["type"] == "output_text")
    choice = data["choices"][0]
    if choice.get("finish_reason") not in ("stop", None):
        raise Failure("Incomplete completion")
    return choice["message"]["content"]


def events(res):
    remaining, fields = LIMIT, []
    while True:
        line = res.readline(remaining + 1)
        if not line:
            break
        remaining -= len(line)
        if remaining < 0:
            raise Failure("Stream too large")
        line = line.rstrip(b"\r\n")
        if not line and fields:
            yield b"\n".join(fields)
            fields.clear()
        elif line.startswith(b"data:"):
            fields.append(line[5:].lstrip(b" "))


def streaming(res, style):
    for raw in events(res):
        if raw == b"[DONE]" and style == "openai":
            return None
        event = json.loads(raw)
        kind = event.get("type")
        if event.get("error") or kind in ("error", "response.failed", "response.incomplete"):
            raise Failure("Provider interrupted the stream")
        text = None
        if style == "openai":
            if event.get("choices"):
                choice = event["choices"][0]
                if choice.get("finish_reason") not in (None, "stop"):
                    raise Failure("Incomplete completion")
                text = choice.get("delta", {}).get("content")
        elif style == "anthropic":
            if kind == "message_stop":
                return None
            if kind == "message_delta" and event["delta"].get("stop_reason") in ("max_tokens", "refusal", "tool_use"):
                raise Failure("No complete text response")
            if kind == "content_block_delta" and event["delta"]["type"] == "text_delta":
                text = event["delta"]["text"]
        elif kind == "response.completed":
            return None
        elif kind == "response.output_text.delta":
            text = event["delta"]
        if text:
            if not isinstance(text, str):
                raise Failure("Invalid text delta")
            emit(delta=text)
    raise Failure("Stream closed before completion")


def main():
    req = json.loads(sys.stdin.buffer.readline(16777217))
    result = request(req)
    if result is not None and not isinstance(result, str):
        raise Failure("Expected a text response")
    if req["stage"] == "chat":
        if result:
            emit(delta=result)
        emit(done=True)
    elif result:
        # Rev independently validates the exact response shape before use.
        emit(result=result)
    else:
        raise Failure("Missing model output")


if __name__ == "__main__":
    try:
        main()
    except Failure as problem:
        emit(error=str(problem))
    except (OSError, http.client.HTTPException):
        emit(error="Connection failed. Check the endpoint and TLS settings")
    except (KeyError, IndexError, TypeError, ValueError, AttributeError, RecursionError):
        emit(error="Invalid endpoint or incompatible model response")
