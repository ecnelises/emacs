# SPDX-License-Identifier: GPL-3.0-or-later
"""Test the editor's DAP client with a controlled peer and optionally LLDB."""
import json
import os
from pathlib import Path
import subprocess
import sys
import time
from tempfile import TemporaryDirectory


def stub():
    rx, tx = sys.stdin.buffer, sys.stdout.buffer
    seq = 0
    source = Path.cwd() / "sample.c"
    log = Path("requests.jsonl")
    bps, line = [], 3
    pending = None

    def send(kind, **message):
        nonlocal seq
        seq += 1
        body = json.dumps(dict(type=kind, seq=seq, **message)).encode()
        tx.write(f"Content-Length: {len(body)}\r\n\r\n".encode() + body)
        tx.flush()
        return seq

    def event(name, **body):
        send("event", event=name, body=body)

    def reply(m, **body):
        send("response", command=m["command"], request_seq=m["seq"], body=body, success=True)

    while header := rx.readline():
        size = int(header.split(b":")[1])
        assert rx.readline() == b"\r\n"
        msg = json.loads(rx.read(size))
        assert "jsonrpc" not in msg
        with log.open("a") as out:
            print(json.dumps(msg), file=out)
        method, args = msg["command"], msg.get("arguments", {})
        if method == "initialize":
            assert not args["supportsRunInTerminalRequest"]
            assert args["linesStartAt1"] and args["columnsStartAt1"]
            reply(msg, supportsConfigurationDoneRequest=True, supportsConditionalBreakpoints=True,
                  supportsSteppingGranularity=True)
        elif method == "launch":
            assert args["cwd"] == str(Path.cwd())
            assert Path(args["program"]) == Path.cwd() / "sample"
            pending = msg
            # Some adapters wait for configurationDone to acknowledge launch.
            event("initialized")
            seq_reverse = send("request", command="runInTerminal",
                               arguments=dict(args=["unsupported-terminal"], cwd=args["cwd"]))
        elif method == "runInTerminal":
            assert msg["request_seq"] == seq_reverse and msg["success"] is False
        elif method == "setBreakpoints":
            assert args["source"]["path"] == str(source)
            bps = [dict(line=b["line"], id=i + 10, verified=True) for i, b in enumerate(args["breakpoints"])]
            reply(msg, breakpoints=bps)
        elif method == "configurationDone":
            reply(msg)
            reply(pending)
            if bps or pending["arguments"]["stopOnEntry"]:
                event("stopped", threadId=1, reason="breakpoint", hitBreakpointIds=[10])
        elif method == "threads":
            reply(msg, threads=[dict(name="Main", id=1), dict(name="Worker", id=2)])
        elif method == "stackTrace":
            reply(msg, stackFrames=[
                dict(id=20, name="twice" if args["threadId"] == 1 else "worker",
                     line=line, column=1, source=dict(path=str(source))),
                dict(id=21, name="main", line=8, column=1, source=dict(path=str(source)))])
        elif method == "scopes":
            reply(msg, scopes=[dict(name="Local variables", presentationHint="locals",
                                    expensive=False, variablesReference=args["frameId"])])
        elif method == "variables":
            ref = args["variablesReference"]
            if ref == 20:
                variables = [dict(name="context", value="Point", type="struct", variablesReference=30),
                             dict(name="number", value="21", type="int", variablesReference=0)]
            else:
                variables = [dict(name="nested" if ref == 30 else "input", value="12", variablesReference=0)]
            reply(msg, variables=variables)
        elif method == "evaluate":
            assert args["context"] == "watch"
            reply(msg, result="21" if args["expression"] == "number" else str(line), variablesReference=0)
        elif method in ("next", "stepIn", "stepOut"):
            line = 4 if method != "stepOut" else 8
            event("continued", threadId=1)
            if Path("hold-step").is_file():
                for _ in range(500):
                    if not Path("hold-step").exists():
                        break
                    time.sleep(.01)
            event("stopped", reason="step", threadId=1)
            reply(msg)  # A late response must not discard the new stop.
        elif method == "pause":
            reply(msg)
            event("stopped", threadId=1, reason="pause")
        elif method == "continue":
            reply(msg)
            event("continued", threadId=1)
            event("output", category="stdout", output="answer 42\r\n")
            event("exited", exitCode=0)
            event("terminated")
        elif method == "disconnect":
            assert args["terminateDebuggee"]
            reply(msg)
            break
        else:
            raise AssertionError(msg)


if sys.argv[1:] == ["--stub"]:
    stub()
    sys.exit()

from editor_pty import editor

source_text = r"""#include <stdio.h>
static int twice(int number) {
 int result = 2 * number;
 return result;
}
int main(void) {
 int value = 21;
 printf("answer %d\n", twice(value));
 return 0;
}
"""
gud = b"\x18\x01"
f5, f9, f10, f11, finish = b"\x1b[15~", b"\x1b[20~", b"\x1b[21~", b"\x1b[23~", b"\x1b[23;2~"
profile = f"""(editor-debug-adapter! 'c {json.dumps(sys.executable)} {json.dumps(str(Path(__file__).resolve()))} "--stub")"""


def mx(name):
    return b"\x1bx" + name.encode() + b"\r"


def run(root, real=False):
    doc, program = root / "sample.c", root / "sample"
    if real:
        doc.write_text(source_text)
        subprocess.run(["cc", "-g", "-O0", str(doc), "-o", str(program)], cwd=root, check=True)
    else:
        program.write_text("#!/bin/sh\nexit 1\n")
        program.chmod(0o700)
    with editor(doc, source_text, "" if real else profile, TMPDIR=str(root)) as (send, check):
        if real:
            send(b"\x0e\x0e\x15" + gud + b"\x02number == 21\r", b"Set conditional breakpoint")
        else:
            send(b"\x0e\x0e" + f9, b"Set breakpoint at sample.c:3")
        send(gud + b"B", b"breakpoints   RET inspect")
        send(b"\r", b"Breakpoint source")
        send(f5 + b"sample\r", b"under debugger?")
        send(b"yes\r", b"Stopped (breakpoint)   sample.c:3 in twice", 25)
        send(gud + b"v", b"number = 21")
        if not real:
            send(b"\r", b"nested = 12")
            send(b"q", b"Debugger view closed")
        send(b"q", b"Debugger view closed")
        send(gud + b"pnumber\r", b"number = 21")
        send(gud + b"wnumber\r", b"Added watch")
        send(gud + b"l", b"#1  main")
        send(b"n\r", b"sample.c:8 in main")
        send(gud + b">", b"sample.c:3 in twice")
        send(f10, b"sample.c:4 in twice", 15)
        send(gud + b"W", b"number = 21")
        send(b"q", b"Debugger view closed")
        if not real:
            send(f11, b"Stopped (step)")
            send(finish, b"sample.c:8 in twice")
            send(gud + b"T", b"Thread 2")
            send(b"n\r", b"sample.c:8 in worker")
        else:
            send(b"\x0e" * 5 + gud + b"\x15", b"sample.c:9 in main", 15)
            listing = send(gud + b"B", b"breakpoints   RET inspect")
            assert b"sample.c:9" not in listing
            send(b"q", b"Debugger view closed")
        send(gud + b"c", b"Program exited 0", 15)
        send(gud + b"o", b"answer 42")
        send(b"q", b"Debugger view closed")
    assert doc.read_text() == source_text


with TemporaryDirectory() as temp:
    root = Path(temp).resolve()
    run(root)
    messages = list(map(json.loads, (root / "requests.jsonl").read_text().splitlines()))
    assert messages[-1]["command"] == "disconnect"
    assert any(msg.get("type") == "response" and msg.get("success") is False for msg in messages)

with TemporaryDirectory() as temp:
    root = Path(temp).resolve()
    doc, program = root / "sample.c", root / "sample"
    program.write_text("#!/bin/sh\nexit 1\n")
    program.chmod(0o700)
    with editor(doc, source_text, profile) as (send, check):
        send(b"\x0e\x0e\x15" + gud + b"\x02number > 10\r", b"Set conditional breakpoint")
        send(gud + b"\x04", b"Removed breakpoint")
        send(gud + b"\x14", b"Set temporary breakpoint")
        send(b"\x15\x03lBsample\r" + b'["a b", "two"]\ryes\r', b"Stopped (breakpoint)")
        send(gud + b"B", b"No breakpoints")
        send(b"q", b"Debugger view closed")
        send(gud + b"\x09", b"Stopped (step)")
        send(gud + b"l", b"#0  twice")
        barrier = root / "hold-step"
        barrier.touch()
        send(gud + b"\x0en", b"2:1")
        barrier.unlink()
        send(b"", b"Stopped. Use C-x C-a C-l")
        send(b"\r", b"Stale debugger view")
        send(b"g", b"stack   RET inspect")
        send(b"q", b"Debugger view closed")
        send(gud + b"\x0c", b"sample.c:4 in twice")
        send(gud + b"\x15", b"Program exited 0")
        send(mx("debug-clear-breakpoints") + b"yes\r", b"Cleared project breakpoints")
        send(mx("debug-restart") + b"yes\r", b"Running sample")
        send(gud + b"\x03", b"Stopped (pause)")
        send(gud + b"qyes\r", b"Debugger stopped")
        program.write_text("#!/bin/sh\nexit 2\n")
        send(mx("debug-restart"), b"Program changed")
        send(gud + b"\x02", b"Set breakpoint")
        doc.write_text("/* changed */\n" + source_text)
        send(gud + b"\x02", b"Save, reconcile and widen")
        send(f5 + b"sample\ryes\r", b"Breakpoint source changed")
    messages = list(map(json.loads, (root / "requests.jsonl").read_text().splitlines()))
    commands = [m["command"] for m in messages]
    assert commands.count("disconnect") == commands.count("launch") == 2
    assert any(msg.get("arguments", {}).get("granularity") == "instruction" for msg in messages)
    for m in messages:
        if m["command"] == "launch":
            assert m["arguments"]["args"] == ["a b", "two"]

if os.environ.get("REV_TEST_LLDB"):
    with TemporaryDirectory() as temp:
        run(Path(temp).resolve(), real=True)
    print("LLDB source breakpoint, stack selection, local, watch, step, output and exit passed")
