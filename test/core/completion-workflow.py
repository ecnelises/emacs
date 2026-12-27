# SPDX-License-Identifier: GPL-3.0-or-later
"""Local and server completions use the same picker, coordinate and edit contracts."""
import json
from pathlib import Path
import sys
from tempfile import TemporaryDirectory
import time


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
            deadline = time.monotonic() + 5
            while Path("hold").exists():
                assert time.monotonic() < deadline
                time.sleep(0.01)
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

    dates = r"""
(define-completion-source! 'scheme 'wrong-mode
  (lambda (v) (error 'test "Wrong major mode")))
(define-completion-source! 'c 'dates
  (lambda (v)
    (let* ((p (selection-point (view-selection v))) (a (- p 3)))
      (and (>= a 0) (string=? (view-read v a p) "@du")
           (list (completion-candidate a p "@due-date" "Date" "calendar" "deadline"))))))
"""
    source = "中文😀 @du"
    with editor(path, source, profile + dates) as (send, check):
        send(b"\x05" + combined, b"Completed")
        check(b"", "中文😀 @due-date")
        check(undo, source)
        send(prefix + combined + b"dead cal" + preview, b"Completion preview")
        send(cancel, b"Cancelled")
        check(b"", source)
        send(combined, b"Completed")
        check(undo, source)
        send(b"\x03z:(define-completion-source! 'c 'dates #f)\r", b"=> dates")
        send(combined, b"No matching completion")
    print("Package source, scalar range, filtered preview, cancellation, undo and removal passed")

    source = "dusk\r\n中文😀 @duTail\r\nend"
    package = r"""
(define-extension! 'custom
  (lambda ()
    (define-completion-source! 'c 'dates
      (lambda (v)
        (let* ((p (selection-point (view-selection v)))
               (text (string-copy "日期\n星期"))
               (row (completion-candidate (- p 3) (+ p 4) text "Custom" "local" "calendar")))
          (string-fill! text #\!)
          (set-local! 'leaked #t)
          (list row))))))
"""
    with editor(path, source, profile + dates + package) as (send, check):
        send(b"\x0e\x05" + 4 * b"\x02" + lsp + b"s", ready)
        reply([dict(label="dueServer")])
        send(direct, b"Completed")
        check(b"", source.replace("@du", "@dueServer"))
        check(undo, source)
        send(combined, b"Completion")
        send(b"cal loc\r", b"Completed")
        check(b"!", source.replace("@duTail", "日期\r\n星期!"))
        check(undo + undo, source)
        send(b"\x03z:(buffer-value 'leaked #f)\r", b"=> #f")
        send(b"\x03z:(unload-extension! 'custom)\r", b"=> custom")
        send(combined, b"Completion")
        send(b"dead\r", b"Completed")
        check(b"", source.replace("@du", "@due-date"))
        check(undo, source)
    print("Server-only request, merged replacements, immutable CRLF text and owner restoration passed")

    probe = r"""
(automatic-completion! #t)
(define-completion-source! 'c 'observed
  (lambda (v)
    (let ((p (selection-point (view-selection v))))
      (call-with-output-file "observed" (lambda (port) (display p port)))
      (list (completion-candidate (- p 2) p "duper")))))
"""
    with editor(path, "duplex d", profile + probe) as (send, check):
        send(b"\x05u", b"duplex  Tab")
        marker = root / "observed"
        assert not marker.exists()
        send(lsp + b"s", ready)
        reply([dict(label="dueServer")])
        hold = root / "hold"
        hold.touch()
        send(combined, b"Requesting completion")
        check(b"x", "duplex dux")
        hold.unlink()
        send(b"", b"Stale language result discarded")
        assert not marker.exists()
        check(undo, "duplex du")
        send(combined, b"Completion")
        assert marker.read_text() == "9"
        send(b"per\r", b"Completed")
        check(b"", "duplex duper")
        check(undo, "duplex du")
    print("Only a fresh explicit completion consulted a package alongside server and buffer words")

    ml = root / "use.ml"
    helper = root / "data_store.ml"
    helper.write_text("let quadruple x = 4 * x\n")
    with editor(ml, "let value = Data_store.quad", companions=[helper]) as (send, check):
        send(b"\x05" + combined, b"Completed")
        check(b"", "let value = Data_store.quadruple")
        check(undo, "let value = Data_store.quad")
    # Project completion can also find members on disk.
    with editor(ml, "Data_store.quad") as (send, check):
        check(b"\x05\x1b/", "Data_store.quadruple")
        check(undo, "Data_store.quad")
    with editor(ml, "let apply = List.") as (send, check):
        rows = send(b"\x05" + combined + b"to_seq" + preview, b"Completion preview")
        assert b"Documentation: val List.to_seq : 'a list -> 'a Seq.t" in rows, rows[-600:]
        send(b"insert\r", b"Completed")
        check(b"", "let apply = List.to_seq")
    with editor(ml, "let apply = List.fold_le") as (send, check):
        send(b"\x05f", b"List.fold_left  1/2  Tab")
        check(b"\t", "let apply = List.fold_left")
        check(undo, "let apply = List.fold_lef")
    with editor(root / "example.rkt", "#lang racket\r\n(string-jo") as (send, check):
        rows = send(b"\x1b>" + prefix + combined + preview, b"Completion preview")
        assert b"Documentation: (string-join strings [separator])" in rows, rows[-600:]
        send(b"insert\r", b"Completed")
        check(b"", "#lang racket\r\n(string-join")
    print("Qualified OCaml names, open and disk modules, Racket forms and signature previews passed")

    for body, error in [
        ("(list (completion-candidate 0 p \"outside\"))", b"must contain point"),
        ("(list (completion-candidate p (+ p 1) \"newline\"))", b"must contain point"),
        ("(list (completion-candidate p p (string (integer->char 27))))", b"Invalid completion text"),
        ("(list \"bad\")", b"Expected a completion candidate"),
        ("(insert! \"oops\")", b"needs an interactive command"),
        ("(let loop () (loop))", b"exceeded time budget"),
    ]:
        bad = f"""(define-completion-source! 'c 'broken
                    (lambda (v) (let ((p (selection-point (view-selection v)))) {body})))"""
        source = "line\r\n@du\r\n"
        with editor(path, source, profile + dates + bad) as (send, check):
            send(b"\x0e\x05" + combined, error)
            check(b"", source)
            send(b"\x03z:(define-completion-source! 'c 'broken #f)\r", b"=> broken")
            send(combined, b"Completed")
            check(b"", source.replace("@du", "@due-date"))
            check(undo, source)
    print("Rejected cross-line, malformed, mutating and runaway sources left text and point intact")
