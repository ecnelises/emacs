# SPDX-License-Identifier: GPL-3.0-or-later
"""Use both switchers, the real M-x list, mode hooks and editing keys."""
from pathlib import Path
import re
from tempfile import TemporaryDirectory

from editor_pty import cancel, editor, scheme, undo


switch, find, reload_keys = b"\x18b", b"\x18\x06", b"\x03,R"


def mx(command):
    return b"\x1bx" + command.encode() + b"\r"


def major(command, name):
    return send(mx(command), b"Major mode: " + name.encode())


def current_mode(expected):
    page = send(b"\x08m", b"*Help*") + send(b"q", b"Cancelled")
    assert re.search(rb"Major mode\s+" + expected.encode() + rb"\b", page), page[-600:]


with TemporaryDirectory() as tmp:
    root = Path(tmp)
    path = root / "notes.txt"
    source = "* Parent\nparent text\n** Child\nchild text\n* Peer\n"
    with editor(path, source) as (send, check):
        frame = major("org-mode", "org")
        assert b"org-mode" in frame and b"parent text" in frame
        folded = send(b"\t", b"Subtree folded")
        assert b"* Peer" in folded and b"parent text" not in folded
        major("fundamental-mode", "fundamental")
        check(b"\t", " " * 8 + source)
        check(undo, source)
        major("org-mode", "org")
        send(reload_keys, b"Reloaded Scheme profile")
        send(b"\t", b"Subtree folded")
        assert b"child text" in major("normal-mode", "text")
        assert path.read_text() == source

    # Check every profile declaration through the real M-x reader. In
    # particular, a suffix rule alone does not make a mode interactive.
    catalog = """
      (with-output-to-file (path-build (getenv "HOME") "registered.txt")
        (lambda ()
          (for-each (lambda (row) (display (car row)) (newline)) (registered-modes))))
    """
    with editor(path, "key=value", catalog) as (send, check):
        registered = set((root / "registered.txt").read_text().splitlines())
        required = set("""
            org c cpp objc objcpp csharp java idl pike awk python sql perl lisp prog markdown
            scheme text asm cperl diff lisp-interaction outline special fortran f90 pascal sgml
            plain-tex rst verilog tcl makefile-gmake conf-space js-json
        """.split())
        assert required <= registered, required - registered
        for name in sorted(registered):
            major(name + "-mode", name)
        assert path.read_text() == "key=value"
    with editor(path, "int main() {") as (send, check):
        major("c++-mode", "cpp")
        check(b"\x05\rreturn 0;", "int main() {\n  return 0;")
        check(b"\x03,/", "int main() {\n  // return 0;")
        check(undo, "int main() {\n  return 0;")
        aliases = {"c++": "cpp", "objc++": "objcpp", "emacs-lisp": "elisp", "sh": "shell",
                   "bash": "shell", "js": "javascript", "makefile": "make", "patch": "diff",
                   "nxml": "xml", "tex": "latex", "mhtml": "html", "conf-unix": "conf"}
        for command, mode in aliases.items():
            major(command + "-mode", mode)
        for language in ("c", "c++", "java", "csharp", "python", "js", "typescript", "go",
                         "ruby", "bash", "json", "yaml", "cmake", "css", "rust"):
            major(language + "-ts-mode", aliases.get(language, language))
        major("text-mode", "text")
        send(mx("font-lock-mode"), b"Syntax colors off")
        send(mx("font-lock-mode"), b"Syntax colors on")
        send(mx("global-font-lock-mode"), b"Default syntax colors off")
        send(mx("global-font-lock-mode"), b"Default syntax colors on")
        send(mx("cc-mode") + b"c++-mode\r", b"Major mode: cpp")
        send(mx("cc-mode") + cancel, b"Cancelled")
        major("set-auto-mode", "text")
        check(b"\t", "int main() {\n  return 0;     ")
    print("M-x, Org cycling, C-family editing and automatic mode restoration passed")

    for header, expected in (
        ('/* class ignored {} */\nconst char *s = "namespace";\nint f(void);', "c"),
        ('auto s = R"txt("class" // namespace\n)txt";', "c"),
        ("#include <string.h>\nstruct Entry { int class; };", "c"),
        ("#include <string>\nstruct Entry { std::string name; };", "cpp"),
        ("struct Renderer final : Base {};", "cpp"),
        ("struct Derived : Base {};", "cpp"),
        ("using C = int;", "cpp"),
        ("// class ignored\n#include <vector>\nint f();", "cpp"),
        ("#pragma once\nnamespace ns { template<class T> class A; }", "cpp"),
    ):
        with editor(path, header) as (send, check):
            major("c-or-c++-mode", expected)
            major("c-or-c++-ts-mode", expected)
        with editor(root / "api.h", header) as (send, check):
            current_mode(expected)
            major("text-mode", "text")
            send(reload_keys, b"Reloaded Scheme profile")
            current_mode("text")
            major("normal-mode", expected)
    with editor(root / "api.h", "namespace ns { }", """(editor-mode! 'c '(".h") "//" 2)""") as (send, check):
        current_mode("c")
        major("c-or-c++-mode", "cpp")
        major("normal-mode", "c")
    print("C/C++ header selection ignores comments and string literals")

    raw = '''#include <iostream>
namespace demo {
class C {
public:
int f() {
const char *x = "}"; // {
if (true) {
return 42;
} else {
return 0;
}
}
};
}
int main() {
switch (value) {
case 0:
return test(
2,
3);
default:
return 0;
}
}
'''
    # Leading spaces from GNU Emacs 31.1, c++-mode with indent-tabs-mode nil.
    columns = [0, 0, 2, 2, 4, 6, 6, 8, 6, 8, 6, 4, 2, 0, 0, 2, 2, 4, 16, 16, 2, 4, 2, 0]
    indented = "".join(" " * n + s for n, s in zip(columns, raw.splitlines(True), strict=True))
    with editor(root / "demo.cc", raw) as (send, check):
        check(b"\x18h\t", indented)
        check(undo, raw)
        check(b"\x18h\x1b\x1c", indented)
    with editor(root / "sample.cpp", "void f() { // }\r\nreturn;\r\n      }\r\n") as (send, check):
        check(b"\x0e\t\x0e\t", "void f() { // }\r\n  return;\r\n}\r\n")
        check(b"\x10\x10\x05\r", "void f() { // }\r\n  \r\n  return;\r\n}\r\n")
    with editor(root / "sample.cpp", "") as (_, check):
        check(b"int n = 1'000; char digit = '1';", "int n = 1'000; char digit = '1';")
    with editor(root / "sample.cpp", "foo()") as (_, check):
        check(b"\x05\x02\rarg\r)!", "foo(\n    arg\n   \n   )!")
    for ext, col in (("c", 4), ("cpp", 4), ("java", 6), ("cs", 6)):
        with editor(root / ("sample." + ext), "void f() {\n  total = next;\n}") as (_, check):
            check(b"\x0e" + b"\x06" * 9 + b"\r!", "void f() {\n  total =\n" + " " * col + "!next;\n}")
        with editor(root / ("sample." + ext), "int xs[] = {\n  1,\n};") as (_, check):
            check(b"\x0e\x05\r2,", "int xs[] = {\n  1,\n  2,\n};")
    for before, after in (
        ("void f() {\n   ", "void f() {\n\n  !"),
        ("void f() {\n  run();", "void f() {\n\n  !run();"),
        ("void f() {\n  }", "void f() {\n\n!}"),
        ("class C {\n    public:", "class C {\n\n!public:"),
        ("void f() {\r\n\t\tx();", "void f() {\r\n\r\n  !x();"),
        ('auto text = R"(\n   data\n)";', 'auto text = R"(\n \n!  data\n)";'),
    ):
        with editor(root / "sample.cpp", before) as (_, check):
            check(b"\x0e\x06\r!", after)
    # Replayed GNU Emacs 31.1 -Q differences, 2026-12-21. An identifier
    # followed by a colon is not a goto label in a class body (GNU keeps
    # the member column). Only "public:" style lines are access labels,
    # so a Java-like "public static int x;" stays a member. GNU -Q gives
    # 23 columns to the members after that line, which is not mirrored.
    with editor(root / "sample.cpp", "class C {\n  public:") as (_, check):
        check(b"\x0e" + b"\x06" * 4 + b"\r!", "class C {\n  pu\n  !blic:")
    for raw, columns in (
        ("class Foo {\npublic static int value;\npublic int func() {\nreturn 2;\n}\n};\n", [0, 2, 2, 4, 2, 0]),
        ("void f() {\nretry:\nx();\n}\n", [0, 1, 2, 0]),
        ("template <class T> void f() {\nretry:\nx();\n}\n", [0, 1, 2, 0]),
        ("struct S\n{\nready:\nint x;\n};\n", [0, 0, 2, 2, 0]),
        ("class W {\npublic slots:\nvoid run();\nprotected :\nint x;\n};\n", [0, 0, 2, 0, 2, 0]),
    ):
        aligned = "".join(" " * n + s for n, s in zip(columns, raw.splitlines(True), strict=True))
        with editor(root / "access.cpp", raw) as (_, check):
            check(b"\x18h" + mx("indent-region"), aligned)
            check(b"\x18h\t", aligned)
    # Intended differences: GNU -Q pairs a quote typed after a digit, and
    # marks the buffer modified when a closer skips whitespace to the
    # next closer. Rev keeps the digit separator and leaves text alone.
    for suffix in ("c", "cpp"):
        with editor(root / ("sample." + suffix), "1") as (_, check):
            check(b"\x05'!", "1'!")
        with editor(root / ("sample." + suffix), "{\n    \n}") as (_, check):
            check(b"\x0e\x05}!", "{\n    \n}!")
    macro = "#define START do { \\\n    int v = 10; \\\n    ++v;\n"
    raw = '''void f() {
const int many = 1'000;
auto l = u8R"abc(quote " {
    undisturbed }
)abc";
if (many) {
return;
}
}
'''
    columns = [0, 2, 2, 0, 0, 2, 4, 2, 0]
    indented = "".join(" " * n + s for n, s in zip(columns, raw.splitlines(True), strict=True))
    with editor(root / "literals.cpp", macro + raw) as (send, check):
        check(b"\x18h\t", macro + indented)
        check(b"\x18h\t", macro + indented)
        check(undo, macro + raw)
    with editor(root / "malformed.c", "{" * 3000 + "\nx;\n") as (send, check):
        send(b"\x18h\t", b"Excessive nesting in region")
        check(cancel, "{" * 3000 + "\nx;\n")
    # Include unbraced statements, continued operators, comment leaders
    # and a closing paren which aligns with the call's opening paren.
    raw = "void f() {\nif (ok)\nx();\nelse\ny();\nint a = b +\nc;\n/* hello\n* world\n*/\ncall(\nx,\ny\n);\n}\n"
    for suffix, columns in (
        ("cc", [0, 2, 4, 2, 4, 2, 4, 2, 3, 3, 2, 7, 7, 6, 0]),
        ("java", [0, 4, 8, 4, 8, 4, 8, 4, 5, 5, 4, 9, 9, 8, 0]),
        ("cs", [0, 4, 8, 4, 8, 4, 8, 4, 5, 5, 4, 8, 8, 4, 0]),
    ):
        aligned = "".join(" " * n + s for n, s in zip(columns, raw.splitlines(True), strict=True))
        with editor(root / ("call." + suffix), raw) as (send, check):
            check(b"\x18h" + mx("indent-region"), aligned)
            check(b"\x18h\t", aligned)
            check(undo, raw)
    for before, width in (
        ("int f() {\n  if (ok)", 4),
        ("int f() {\n  if (ok)\n    return true;", 2),
        ("int f() {\n  /* hello", 5),
        ("int f() {\n  call( x,", 8),
        ("int f() {\n  return x &&", 4),
        ("int f() {\n  auto x =", 2),
    ):
        with editor(root / "new.cc", before) as (send, check):
            check(b"\x1b>\r", before + "\n" + " " * width)
            check(undo, before)
    # Compare complete indented text, then check idempotence. The
    # innermost unbraced if owns the first else, even without braces.
    for aligned in (
        """template<typename T>
struct X {
  T x;
};
class Widget {
public :
  Widget(int x)
    : val(x),
      foo(0) {
  }
private:
  int val;
  int foo;
};
""",
        """auto f = [](int a) {
  return a + 1;
 };
void test() {
  std::sort(a, b, [](auto x, auto y) {
    return x < y;
  });
}
""",
        """int f() {
  if (p)
    if (x)
      a();
    else if(y)
      b();
    else
      c();
  else
    d();
}
""",
        """void f() {
  int a = foo ?
    bar :
    baz;
  foo()
    .bar()
    .baz();
  std::cout << "hello"
            << " world"
            << std::endl;
}
""",
        """void f() {
  switch (i) {
  case 1: {
    run();
    break;
  }
  default: break;
  }
}
""",
    ):
        raw = "".join(line.lstrip() for line in aligned.splitlines(True))
        with editor(root / "modern.cpp", raw) as (_, check):
            check(b"\x18h\t", aligned)
            check(b"\x18h" + mx("indent-region"), aligned)
            check(undo, raw)
    print("C++ line and region indentation, labels, nested expressions, CRLF and undo passed")

    code = 'const char *url = "a://b";'
    with editor(root / "comment.cpp", code) as (send, check):
        check(b"\x1b;note", code.ljust(32) + "// note")
        check(b"\x01\x1b;new ", code.ljust(32) + "// new note")
        check(b"\x18h\x1b;", "// " + code.ljust(32) + "// new note")
        check(b"\x18h" + mx("comment-line"), code.ljust(32) + "// new note")
    with editor(root / "comment.c", "int n;\r\n") as (send, check):
        check(mx("comment-dwim") + b"integer", "int n;".ljust(32) + "/* integer */\r\n")
    with editor(root / "comment.py", 'print("#")') as (send, check):
        check(b"\x1b;ok", 'print("#")'.ljust(32) + "# ok")
    print("M-; visits and inserts comments without mistaking strings for delimiters")

    extra = """
      (import (cf extensions))
      (editor-mode! 'demo '(".demo") "##" 3)
      (mode-hook! 'demo (lambda (path) (set-local! 'mode-line-format '(buffer "DEMO!" mode))))
      (mode-hook! 'cpp (lambda (path) (error 'demo "Rejected by cpp hook")))
    """
    with editor(path, "one", extra) as (send, check):
        assert b"DEMO!" in major("demo-mode", "demo")
        assert b"DEMO!" in send(mx("c++-mode"), b"Rejected by cpp hook")
        check(b"\t", "   one")
        assert b"DEMO!" not in major("c-mode", "c").split(b"\x1b[H")[-1]
        check(b"\x01\t", "one")
        major("demo-mode", "demo")
        send(b"\x18\x17example.c\r", b"Saved")
        assert b"DEMO!" not in send(b"\x08m", b"*Help*").split(b"\x1b[H")[-1]
        assert b"Major mode    c" in send(b"q", b"Cancelled")
    print("Custom mode, hook rollback and mode-local settings passed")

    for consult in (False, True):
        config = {}
        if consult:
            profile = root / "profile.scm"
            profile.write_text((scheme / "init.scm").read_text().replace(
                "(consult-commands)", '(bind-command (consult-commands) "consult-buffer" "C-x b")'))
            config["CHEZ_EDITOR_PROFILE"] = str(profile)
        with editor(path, "unchanged", **config) as (send, check):
            label = "计划 draft.org".encode()
            send(switch + label + cancel, b"Cancelled")
            send(switch + label + b"\r", b"New buffer: " + label)
            assert not (root / label.decode()).exists()
            current_mode("org")
            major("fundamental-mode", "fundamental")
            major("normal-mode", "org")
            send(b"* Title\rbody" + switch + b"\r", b"1/2")
            send(switch + label + b"\r", b"2/2")
            send(b"\x01\x10\t", b"Subtree folded")
            name = "consult.org" if consult else "saved.org"
            send(b"\x18\x17" + name.encode() + b"\r", b"Saved")
            assert (root / name).read_text() == "* Title\nbody"
            assert not (root / label.decode()).exists()
            send(switch + b"notes.txt\r", b"1/2")
            check(b"!", "!unchanged")
            send(mx("switch-to-buffer") + b"notes\r", b"New buffer: notes")
            current_mode("fundamental")
            send(b"\x18k", b"Buffer closed")
            send(b"\x18\x1b[D", b"2/2")
            send(b"\x18\x1b[C", b"1/2")
            # Match both an open file and its directory, but take the
            # typed name literally. Repeating the name never duplicates it.
            send(switch + b"notes\n", b"New buffer: notes")
            send(switch + b"notes.txt\n", b"1/3")
            send(switch + b"notes\n", b"3/3")
            send(b"\x18k", b"Buffer closed")
            send(switch + b"sub/name.c\r", b"New buffer: sub/name.c")
            current_mode("c")
            assert not (root / "sub").exists()
    print("C-x b and consult-buffer creation, cancellation, MRU switching and Save As passed")

    (root / "sub").mkdir()
    other = root / "sub/notes.txt"
    other.write_text("sibling")
    numeric = "(import (only (cf extensions) set-default!)) (set-default! 'uniquify-buffer-name-style #f)"
    with editor(path, "main", numeric) as (send, check):
        send(find + b"sub/notes.txt\r", b"2/2")
        send(switch + b"notes.txt\r", b"1/2")
        send(switch + b"notes.txt<2>\r", b"2/2")
        check(b"!", "!sibling", other)
        assert path.read_text() == "main"
        send(switch + b"notes.txt\r", b"1/2")
        send(b"\x18k", b"Buffer closed")
        send(switch, b"notes.txt<2>")
        send(cancel, b"Cancelled")
    print("Duplicate basenames disambiguated by buffer name")
