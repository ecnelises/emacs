# SPDX-License-Identifier: GPL-3.0-or-later
"""A private LSP peer tests action requests, edit review and invalidation."""
import json
from pathlib import Path
import shutil
import sys
from tempfile import TemporaryDirectory


def pos(line, column):
    return dict(line=line, character=column)


def area(row, start, end, end_row=None):
    return dict(start=pos(row, start), end=pos(row if end_row is None else end_row, end))


def edit(value, *where):
    return dict(newText=value, range=area(*where))


def stub():
    rx, tx = sys.stdin.buffer, sys.stdout.buffer

    def send(**body):
        data = json.dumps(dict(jsonrpc="2.0", **body)).encode()
        tx.write(f"Content-Length: {len(data)}\r\n\r\n".encode() + data)
        tx.flush()

    versions = {}
    other = Path("other.c").resolve().as_uri()
    while header := rx.readline():
        size = int(header.split(b":")[1])
        assert rx.readline() == b"\r\n"
        msg = json.loads(rx.read(size))
        method, args = msg["method"], msg["params"]
        doc = args.get("textDocument", {})
        uri = doc.get("uri")
        if method == "initialize":
            caps = args["capabilities"]
            assert not caps["workspace"]["applyEdit"]
            assert "edit" in caps["textDocument"]["codeAction"]["resolveSupport"]["properties"]
            assert caps["textDocument"]["semanticTokens"]["requests"]["full"]
            result = dict(capabilities=dict(codeActionProvider=dict(resolveProvider=True),
                                           inlayHintProvider=True, semanticTokensProvider=dict(
                                               full=True, legend=dict(tokenTypes=["function", "class"],
                                                                      tokenModifiers=["deprecated"]))))
        elif method in ("textDocument/didOpen", "textDocument/didChange"):
            versions[uri] = doc["version"]
            send(method="textDocument/publishDiagnostics", params=dict(
                uri=uri, version=doc["version"], diagnostics=[
                    dict(range=area(0, 0, 3), message="Fix here", data=42),
                    dict(range=area(1, 1, 3), message="Elsewhere")]))
            continue
        elif method == "textDocument/didClose":
            versions.pop(uri)
            continue
        elif method == "textDocument/inlayHint":
            assert args["range"]["start"] == pos(0, 0)
            result = [dict(position=pos(1, 3), label=[dict(value=": "), dict(value="Hint")], paddingLeft=True),
                      dict(position=pos(0, 2), label="注", paddingRight=True),
                      dict(position=pos(1, 3), label="!", paddingRight=True)]
            if uri.endswith("hints.c"):
                result.extend([dict(position=pos(1, 0), label="A"), dict(position=pos(1, 1), label="B")])
            if Path("bad-layer").exists():
                result = [dict(position=pos(0, 1), label="broken")]
        elif method == "textDocument/semanticTokens/full":
            result = dict(data=[0, 2, 1, 1, 1, 1, 0, 3, 0, 0])
        elif method == "textDocument/codeAction":
            key = Path("case").read_text()
            context = args["context"]
            only = context.get("only", [])
            assert context["triggerKind"] == 1
            assert "position" not in args
            if key == "quick":
                assert only == ["quickfix"] and args["range"] == area(0, 0, 0)
                assert [d["data"] for d in context["diagnostics"]] == [42]
            if key == "organize":
                assert only == ["source.organizeImports"]
            if key == "region":
                assert only == ["refactor"] and args["range"] == area(0, 0, 2)
            kind = only[0] if only else "quickfix"
            obj = dict(title="Repair 中文", kind=kind, isPreferred=True)
            edits = [edit("bar", 1, 0, 3), edit("// ", 0, 0, 0), edit("first ", 0, 0, 0),
                     edit("y", 0, 2, 3)]
            if key == "overlap":
                edits.append(edit("!", 1, 1, 3))
            elif key == "surrogate":
                edits = [edit("", 0, 1, 2)]
            elif key == "crlf":
                edits = [edit("", 0, 3, 4)]
            elif key == "reversed":
                edits = [edit("", 1, 1, 2, 0)]
            elif key == "annotated":
                edits = [dict(edit("!", 1, 0, 0), annotationId="unreviewed")]
            changes = [dict(textDocument=dict(uri=uri, version=versions[uri]), edits=edits),
                       dict(textDocument=dict(uri=other, version=versions.get(other)),
                            edits=[edit("new\nsecond", 0, 0, 3, 1)])]
            if key == "stale":
                changes[0]["textDocument"]["version"] = -1
            elif key == "fileop":
                changes.append(dict(kind="delete", uri=other))
            elif key == "outside":
                changes[1]["textDocument"]["uri"] = Path("../parent.c").resolve().as_uri()
            elif key == "duplicate":
                changes.append(changes[0])
            obj["edit"] = dict(documentChanges=changes)
            if key == "command":
                obj["command"] = dict(command="test.doNothing", title="Not a text edit")
            elif key == "disabled":
                obj["disabled"] = dict(reason="Busy")
            elif key == "organize":
                del obj["edit"]
                obj["data"] = dict(uri=uri, token="水")
            elif key == "region":
                obj["edit"] = dict(changes={uri: [edit("refactored", 0, 0, 2)]})
            elif key == "mismatch":
                obj["kind"] = "refactor"
            result = [obj]
            if key == "chooser":
                result.insert(0, dict(title="Second choice", kind=kind,
                                      edit=dict(changes={uri: [edit("choose", 1, 0, 3)]})))
        elif method == "codeAction/resolve":
            assert args["data"]["token"] == "水"
            file = args["data"]["uri"]
            result = dict(args, edit=dict(changes={file: [edit("#include <foo>\r\n", 0, 0, 0)]}))
        elif method in ("textDocument/formatting", "textDocument/rangeFormatting"):
            assert args["options"]["tabSize"] >= 1 and isinstance(args["options"]["insertSpaces"], bool)
            if method.endswith("rangeFormatting"):
                assert args["range"] == area(0, 0, 2)
            result = [edit("fmt", 0, 0, 2)]
        elif method in ("textDocument/implementation", "textDocument/typeDefinition", "textDocument/declaration"):
            result = [dict(targetUri=uri, targetSelectionRange=area(0, 2, 3), targetRange=area(0, 0, 3))]
        elif method == "textDocument/references":
            assert args["context"]["includeDeclaration"]
            result = [dict(uri=uri, range=area(0, 2, 3)), dict(uri=other, range=area(1, 0, 3))]
        elif method == "textDocument/documentSymbol":
            result = [dict(name="Type", kind=5, selectionRange=area(0, 2, 3), children=[
                dict(name="method", kind=6, selectionRange=area(1, 0, 3))])]
        elif method == "workspace/symbol":
            assert args == dict(query="Other")
            result = [dict(name="Other", kind=5, location=dict(uri=other, range=area(1, 0, 3)))]
        elif method in ("textDocument/prepareCallHierarchy", "textDocument/prepareTypeHierarchy"):
            result = [dict(uri=uri, name="Root", kind=12, range=area(0, 0, 3),
                           selectionRange=area(0, 2, 3), data={"secret": 123})]
        elif method.startswith(("callHierarchy/", "typeHierarchy/")):
            current = args["item"]
            assert current["data"] == {"secret": 123}
            def node(name, row):
                return dict(current, name=name, range=area(row, 0, 3), selectionRange=area(row, 0, 3))
            if method == "callHierarchy/incomingCalls":
                caller = "Caller" if current["name"] == "Root" else "Root"
                result = [{"from": node(caller, 1), "fromRanges": [area(1, 1, 3)]}]
            elif method == "callHierarchy/outgoingCalls":
                result = [dict(to=node("Callee", 1), fromRanges=[area(0, 2, 3)])]
            elif method == "typeHierarchy/supertypes":
                result = [node("Base", 0)]
            else:
                result = [node("Child", 1)]
        elif method == "textDocument/signatureHelp":
            result = dict(signatures=[dict(label="foo(int, int)")], activeParameter=1)
        elif method == "workspace/executeCommand":
            Path("unexpected-command").touch()
            raise AssertionError("Server command was executed")
        else:
            continue
        send(id=msg["id"], result=result)


if sys.argv[1] == "--stub":
    stub()
    sys.exit(0)

from editor_pty import editor, save, undo, redo

lsp, apply, save_all = b"\x03l", b"\x03\x03", b"\x15\x18s"
script, python = (json.dumps(str(Path(p).resolve()), ensure_ascii=False) for p in (__file__, sys.executable))
profile = f"""(editor-server! 'c {python} {script} "--stub")"""
source, sibling = "😀x\r\nfoo()\r\n", "old\nend\n"
with TemporaryDirectory(prefix="rev-actions-") as tmp:
    root = Path(tmp).resolve()
    repo = root / "project 空"
    repo.mkdir()
    (repo / ".chez-project").touch()
    current, other, case = repo / "main.c", repo / "other.c", repo / "case"
    (root / "parent.c").write_text(sibling)
    other.write_text(sibling)

    with editor(current, source, profile) as (send, check):
        send(lsp + b"s", b"ready  1 documents")
        send(lsp + b"n", b"Diagnostics")
        send(b"here\r", b"Fix here")
        for key, reason in [("command", b"Server commands"), ("disabled", b"No matching"),
                            ("fileop", b"File operations"), ("overlap", b"overlapping"),
                            ("surrogate", b"overlapping"), ("crlf", b"overlapping"),
                            ("reversed", b"overlapping"), ("stale", b"stale server version"),
                            ("annotated", b"unexpected edits"), ("duplicate", b"Duplicate document"),
                            ("outside", b"local source"), ("mismatch", b"No matching")]:
            case.write_text(key)
            send(lsp + b"q", reason)
        assert not (repo / "unexpected-command").exists()
        case.write_text("quick")
        screen = send(lsp + b"q", b"Review code action")
        assert "+// first 😀y".encode() in screen and b"+second" in screen, screen[-750:]
        send(b"n", b"Proposed change")
        send(b"q", b"Code action cancelled")
        send(save_all, b"Saved 0 buffers")
        send(lsp + b"q", b"Review code action")
        other.write_text("externally changed\n")
        send(apply, b"changed on disk")
        send(b"\x03\x0b", b"Code action cancelled")
        send(save_all, b"Saved 0 buffers")
        assert other.read_text() == "externally changed\n"
        other.write_text(sibling)
        send(lsp + b"q", b"Review code action")
        send(apply, b"Applied 4 edits in 2 files")
        assert current.read_bytes() == source.encode() and other.read_text() == sibling
        send(undo + save_all, b"Saved 0 buffers")
        send(redo + save_all, b"Saved 2 buffers")
        assert current.read_bytes() == "// first 😀y\r\nbar()\r\n".encode()
        assert other.read_text() == "new\nsecond\n"
    print("LSP code action review, UTF-16/CRLF, same-position inserts, disk races and group undo passed")

    other.write_text(sibling)
    with editor(current, source, profile) as (send, check):
        send(lsp + b"s", b"ready  1 documents")
        case.write_text("organize")
        send(lsp + b"o", b"Review code action")
        send(apply, b"Applied 1 edit in 1 file")
        check(b"", "#include <foo>\r\n" + source)
        check(undo, source)
        case.write_text("chooser")
        send(lsp + b"a", b"Code actions")
        send(b"second\r", b"Review code action")
        send(apply, b"Applied 1 edit")
        check(b"", source.replace("foo", "choose"))
        check(undo, source)
        case.write_text("region")
        select = b"\x1b<\x00\x06"
        send(select + lsp + b"e", b"Review code action")
        send(apply, b"Applied 1 edit")
        check(b"", source.replace("😀", "refactored"))
        check(undo, source)
        send(b"\x07" + select + lsp + b"g", b"Review code action")
        send(b"q", b"Code action cancelled")
        send(b"\x07" + lsp + b"F", b"Review code action")
        send(apply, b"Applied 1 edit")
        check(b"", source.replace("😀", "fmt"))
    print("LSP resolve, organize imports, action picker, selected range and formatting passed")

    with editor(current, source, profile) as (send, check):
        send(lsp + b"s", b"ready  1 documents")
        send(lsp + b"(", b"foo(int, int)   argument 2")
        for key, msg in [(b"t", b"type definition"), (b"D", b"declaration"), (b"I", b"implementation")]:
            send(lsp + key, b"Server " + msg)
        send(lsp + b"S", b"Document symbols")
        send(b"method\r", b"Server symbol")
        send(lsp + b"u", b"References")
        send(b"other\r", b"Server reference")
        send(b"\x1b," + lsp + b"wOther\r", b"Server symbol")
        check(b"there ", "old\nthere end\n", file=other)
        assert current.read_bytes() == source.encode()
    print("LSP signatures, LocationLink, document tree, references and workspace symbol jumps passed")

    with editor(current, source, profile) as (send, check):
        send(lsp + b"s", b"ready  1 documents")
        send(lsp + b"c", b"Callers of Root (1)")
        send(b"expand caller\r", b"Callers of Caller (1)")
        send(b"back root\r", b"Callers of Root (1)")
        send(b"call site\r", b"Visited Caller")
        check(b"a", source.replace("foo", "faoo"))
        check(undo, source)
        send(lsp + b"C", b"Callees of Root (1)")
        send(b"visit callee\r", b"Visited Callee")
        send(lsp + b"y", b"Supertypes of Root (1)")
        send(b"show subtypes\r", b"Subtypes of Root (1)")
        send(b"visit child\r", b"Visited Child")
        check(b"b", source.replace("foo", "bfoo"))
    print("Callers, callees, call site visits, cyclic expansion, back and type hierarchy passed")

    with editor(current, source, profile) as (send, check):
        send(lsp + b"s", b"ready  1 documents")
        colors = send(lsp + b"T", b"Semantic tokens on   2 styled ranges")
        # The diagnostic overrides the final two letters of foo.
        assert b"\x1b[38;5;64mf\x1b[0m" in colors, colors[-750:]
        hints = send(lsp + b"H", b"Inlay hints on")
        assert b": Hint! " in hints and "注 ".encode() in hints, hints[-750:]
        # Column 4 after the gutter, then 5 source and 9 hint cells.
        send(b"\x0e\x05", b"\x1b[2;18H")
        check(b"Z", "😀x\r\nfoo()Z\r\n")
        send(b"", b": Hint! ")
        check(undo, source)
        send(lsp + b"H", b"Inlay hints off")
        send(lsp + b"T", b"Semantic tokens off")
        (repo / "bad-layer").touch()
        send(lsp + b"H", b"Invalid or overlapping ranges")
        (repo / "bad-layer").unlink()
        send(lsp + b"(", b"foo(int, int)   argument 2")
        send(b"\x1bxeglot-momentary-inlay-hints\r", b"Inlay hints until next edit")
        send(b"\x1b<z" + save, b"Saved")
        assert current.read_bytes() == ("z" + source).encode()
    print("Inlay projection, automatic refresh, semantic tokens and rejection of invalid UTF-16 passed")

    with editor(current, source, profile) as (send, check):
        send(lsp + b"s", b"ready  1 documents")
        send(lsp + b"(", b"foo(int, int)")
        send(lsp + b"L", b"Language servers   1")
        info = send(b"\r", b"Language connection")
        assert b"main.c" in info and b"codeActionProvider" in info
        events = send(b"e", b"Language events")
        assert b"textDocument/signatureHelp" in events
        assert b"foo(int, int)" not in events and b"Fix here" not in events
        send(b"q", b"Language report closed")
        send(b"q", b"*Language Servers*")
        send(b"ryes\r", b"ready  1 documents")
        send(b"g", b"Language servers   1")
        send(b"kno\r", b"Cancelled")
        send(b"kyes\r", b"Language server stopped")
        send(b"g", b"Language servers   0")
        send(b"q", b"Language report closed")
        send(lsp + b"(", b"Use C-c l s")
        send(lsp + b"s", b"ready  1 documents")
        send(b"\x1bxeglot-shutdown-all\ryes\r", b"All language servers stopped")
    print("Language session list, document versions, event metadata, restart and stop passed")

    clangd = shutil.which("clangd")
    if clangd:
        opts = f'(editor-server! \'c {json.dumps(clangd)} "--background-index=false" "--clang-tidy=false" "--enable-config=false" "--log=error")'
        invalid = "int main() { /*😀*/ return 0 }\n"
        fixed = invalid.replace("0 }", "0; }")
        with editor(current, invalid, opts) as (send, check):
            send(lsp + b"s", b"clangd ready")
            send(lsp + b"n", b"after return statement")
            send(lsp + b"q", b"Review code action")
            send(apply, b"Applied 1 edit")
            assert current.read_text() == invalid
            send(lsp + b"n", b"No server diagnostics")
            check(b"", fixed)
            check(undo, invalid)
        messy = "int   foo ( ){return  1;}\n"
        with editor(current, messy, opts) as (send, check):
            send(lsp + b"s", b"clangd ready")
            send(lsp + b"F", b"Review code action")
            send(apply, b"Applied ")
            check(b"", "int foo() { return 1; }\n")
            check(undo, messy)
        print("Live clangd quick fix, cleared diagnostic, format and undo passed")
        import re
        import subprocess
        version = subprocess.check_output([clangd, "--version"], text=True, errors="replace")
        major = re.search(r"clangd version (\d+)", version)
        if major and int(major.group(1)) >= 18:
            cpp = repo / "live.cpp"
            unit = "int double_it(int count);\nint test() { auto x = double_it(42); return x; }\n"
            with editor(cpp, unit, opts.replace("'c ", "'cpp ")) as (send, check):
                send(lsp + b"s", b"clangd ready")
                send(lsp + b"n", b"No server diagnostics")
                tokens = send(lsp + b"T", b" styled ranges")
                assert b"Semantic tokens on   0" not in tokens[-140:]
                labels = send(lsp + b"H", b"Inlay hints on")
                assert b"count:" in labels or b": int" in labels, labels[-760:]
                check(b"", unit)
            print("Live clangd semantic tokens and inlay hints passed")
