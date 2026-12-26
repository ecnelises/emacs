# SPDX-License-Identifier: GPL-3.0-or-later
"""Local and server completions use the same picker, coordinate and edit contracts."""
import json
from pathlib import Path
import sys
from tempfile import TemporaryDirectory


def stub():
    rx, tx = sys.stdin.buffer, sys.stdout.buffer
    while header := rx.readline():
        size = int(header.split(b":")[1])
        assert rx.readline() == b"\r\n"
        msg = json.loads(rx.read(size))
        method = msg["method"]
        if method == "initialize":
            caps = msg["params"]["capabilities"]["textDocument"]["completion"]
            assert caps["completionItem"]["snippetSupport"]
            assert caps["completionItem"]["insertReplaceSupport"]
            assert "editRange" in caps["completionList"]["itemDefaults"]
            Path("connected").touch()
            result = {"capabilities": {"completionProvider": {}}}
        elif method == "textDocument/completion":
            result = json.loads(Path("reply.json").read_text())
        elif method == "workspace/executeCommand":
            Path("unwanted-command").touch()
            continue
        else:
            continue
        body = json.dumps(dict(jsonrpc="2.0", id=msg["id"], result=result)).encode()
        tx.write(f"Content-Length: {len(body)}\r\n\r\n".encode() + body)
        tx.flush()


if sys.argv[1] == "--stub":
    stub()
    sys.exit()

from editor_pty import cancel, editor, undo

lsp = b"\x03l"
combined = lsp + b"\t"
direct = lsp + b"/"
ready = b"ready  1 documents"
prefix, menu, preview = b"\x15", b"\n", b"\np"
profile = f"""(import (cf extensions))
(automatic-completion! #f)
(editor-server! 'c {json.dumps(sys.executable)} {json.dumps(str(Path(__file__).resolve()))} "--stub")
"""


def area(a, b, line=1):
    return dict(start=dict(line=line, character=a), end=dict(line=line, character=b))


def reply(items):
    (root / "reply.json").write_text(json.dumps(items))


with TemporaryDirectory() as tmp:
    root = Path(tmp)
    (root / ".chez-project").touch()
    path = root / "main.c"
    source = "squareLocal sq"
    with editor(path, source, profile) as (send, check):
        send(b"\x05" + combined, b"Completed")
        check(b"", "squareLocal squareLocal")
        check(undo, source)
        assert not (root / "connected").exists()
        send(lsp + b"s", ready)
        reply([dict(label="squareLocal")])
        send(combined, b"Completed")  # Duplicate local + server item needs no picker.
        check(b"", "squareLocal squareLocal")
        check(undo, source)
        reply([dict(label="sqrt", documentation={"kind": "markdown", "value": "positive root"},
                    detail="number", insertText="sqrt()", filterText="square")])
        send(combined, b"Completion")
        send(b"root number\r", b"Completed")
        check(b"", "squareLocal sqrt()")
        check(undo, source)
        reply([dict(label=f"sq{i:05}") for i in range(20000)])
        send(direct, b"Completion", 12)
        send(b"sq1999" + 9 * b"\x0e" + preview, b"Completion preview")
        send(b"back\r", b"Completion 10/10  Filter: sq1999")
        send(menu + b"b", b"Completion 10/10  Filter: sq1999")
        send(menu + b"i", b"Completed")
        check(b"", "squareLocal sq19999")
        check(undo, source)
        reply([])
        send(direct, b"No matching server completion")
        send(combined, b"Completed")
        check(b"", "squareLocal squareLocal")
    print("Local candidates, connected server, deduplication, documentation and full-set filtering passed")

    with editor(path, "square squeeze sq", profile) as (send, check):
        send(b"\x05" + combined + b"are" + preview, b"Completion preview")
        send(cancel, b"Cancelled")
        check(b"", "square squeeze sq")
        send(combined + b"are" + menu + b"w", b"Copied")
        check(b"\x19", "square squeeze sqsquare")
        check(undo, "square squeeze sq")
    with editor(path, "square sq", profile) as (send, check):
        send(b"\x05" + prefix + combined + preview, b"Completion preview")
        send(b"insert\r", b"Completed")
        check(b"", "square square")
        check(undo, "square sq")
    print("Local preview, cancel, copy, forced picker and acceptance with one undo passed")

    source = "one\r\n😀 sqTail\r\nlast\r\n"
    here = b"\x0e\x05" + 4 * b"\x02"
    edit = dict(insert=area(3, 5), replace=area(3, 9))
    primary = dict(label="square", textEdit=dict(edit, newText="平方()"), filterText="square",
                   command=dict(title="unwanted", command="example.command"))
    with editor(path, source, profile) as (send, check):
        send(here + lsp + b"s", ready)
        reply([dict(label="sq", textEdit=dict(range=area(3, 10), newText="sqBAD")), primary])
        send(direct, b"Completed")
        check(b"", source.replace("sqTail", "平方()"))
        check(undo, source)
        reply([dict(primary, additionalTextEdits=[
            dict(range=area(0, 0, 2), newText="after\r\n"),
            dict(range=area(0, 0, 0), newText="前😀\n")])])
        send(prefix + direct, b"Completion 1/1")
        page = send(preview, b"Completion preview")
        assert b'Before: "sqTail"' in page and 'After: "平方()"'.encode() in page, page
        assert b"Additional edits require separate review" in page
        send(b"copy\r", b"Copied")
        check(b"\x19", source.replace("sqTail", "sq平方()Tail"))
        check(undo, source)
        send(prefix + combined, b"Completion 1/1")
        send(preview, b"Completion preview")
        send(b"insert\r", b"Review completion")
        send(b"\r", b"Completion cancelled")
        check(b"", source)
        send(direct, b"Review completion")
        send(b"\x0e\r", b"Completed")
        changed = "前😀\r\n" + source.replace("sqTail", "平方()").replace("last", "after\r\nlast")
        check(b"!", changed.replace("平方()", "平方()!"))
        check(undo, changed)
        check(undo, source)
        reply([dict(primary, additionalTextEdits=[dict(range=area(4, 4), newText="oops")])])
        send(direct, b"Overlapping completion edits")
        for bounds in (area(1, 5), area(3, 10), area(3, 4), area(3, 5, 2),
                       dict(insert=area(3, 5), replace=area(2, 9))):
            reply([dict(label="sq", textEdit=dict(bounds if "insert" in bounds else {"range": bounds},
                                                  newText="sqBAD"))])
            send(direct, b"Invalid completion edit range")
        check(b"", source)
        assert not (root / "unwanted-command").exists()
    print("UTF-16 and CRLF ranges, reviewed edits, point, atomic undo and invalid ranges passed")

    with editor(path, source, profile) as (send, check):
        send(here + lsp + b"s", ready)
        reply(dict(itemDefaults=dict(editRange=edit, insertTextFormat=2),
                   items=[dict(label="square", filterText="square", textEditText="call(${1:值}, $1, ${2|X,Y|})$0;")]))
        send(prefix + direct, b"Completion 1/1")
        page = send(preview, b"Completion preview")
        assert 'Defaults: "call(值, 值, X);"'.encode() in page, page
        send(b"copy\r", b"Copied")
        check(b"\x19", source.replace("sqTail", "sqcall(值, 值, X);Tail"))
        check(undo, source)
        send(direct, b"Field 1")
        send(b"abc\r", b"Field 2")
        send(cancel, b"Cancelled")
        check(b"", source)
        send(direct, b"Field 1")
        send(b"\r", b"Field 2")
        send(b"\x0e\r", b"Completed")
        check(b"!", source.replace("sqTail", "call(值, 值, Y)!;"))
        check(undo + undo, source)
        reply([dict(label="square", insertTextFormat=2,
                    textEdit=dict(range=area(3, 9), newText="start\n$0\r\nend"))])
        send(prefix + direct, b"Completion 1/1")
        send(menu + b"w", b"Copied")
        check(b"\x19", source.replace("sqTail", "sqstart\r\n\r\nendTail"))
        check(undo, source)
        send(direct, b"Completed")
        check(b"!", source.replace("sqTail", "start\r\n!\r\nend"))
        check(undo + undo, source)
        for template in ("sq$VARIABLE", "sq${1:${2:nested}}", "sq${1/x/y/}", "sq$0$0"):
            reply([dict(label="sq", insertTextFormat=2, insertText=template)])
            send(direct, b"Unsupported snippet syntax")
        check(b"", source)
    print("List defaults, mirrored snippet fields, choices, cancellation and final stop passed")

    extra = r"""
(define-extension! 'sample
  (lambda ()
    (define-snippet! 'c "pair" "[$2, ${1:left}, $2]$0." "Create a pair")))
"""
    with editor(path, "pai", profile + extra) as (send, check):
        send(b"\x05" + combined, b"Field 1")
        send("甲\r".encode(), b"Field 2")
        send(b"beta\r", b"Completed")
        check(b"!", "[beta, 甲, beta]!.")
        check(undo + undo, "pai")
        send(b"\x03z:(unload-extension! 'sample)\r", b"=> sample")
        send(combined, b"No matching completion")
    print("Profile snippets, field order and extension removal passed")
