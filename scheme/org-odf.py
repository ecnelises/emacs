# SPDX-License-Identifier: GPL-3.0-or-later
"""Isolated pipe converter. The editor owns *all* file I/O and overwrites."""
import io
import json
from pathlib import Path, PurePosixPath
import re
import subprocess
import sys
import xml.etree.ElementTree as ET
from zipfile import ZipFile, ZIP_STORED, ZIP_DEFLATED

LIMIT = 16 * 1024 * 1024
ODF = "application/vnd.oasis.opendocument.formula"
NS = "http://www.w3.org/1998/Math/MathML"
OUTPUTS = {"odt": "odt", "docx": "docx", "txt": "plain", "html": "html5", "md": "gfm"}


def pandoc(data, reader, writer, *args):
    for prefix in ("/opt/homebrew/bin", "/usr/local/bin", "/usr/bin"):
        program = Path(prefix) / "pandoc"
        if program.is_file():
            break
    else:
        raise ValueError("OpenDocument export requires Pandoc")
    p = subprocess.run([str(program), "--sandbox", "--from", reader, "--to", writer,
                        "--output=-", *args], input=data, capture_output=True,
                       timeout=22, cwd="/")
    if p.returncode:
        raise ValueError("Pandoc could not convert the document")
    if len(p.stdout) > LIMIT - 4:
        raise ValueError("Document too large")
    return p.stdout


def mathml(data):
    if not 0 < len(data) <= 4096 or any(c in data for c in (b"$", b"\n", b"\r", b"\0")):
        raise ValueError("Expected one LaTeX formula")
    html = pandoc(b"$$" + data + b"$$\n", "markdown-raw_tex-raw_html", "html", "--mathml")
    match = re.fullmatch(rb"<p>\s*(<math .*?</math>)\s*</p>\s*", html, re.S)
    if not match or ET.fromstring(match[1]).tag != "{" + NS + "}math":
        raise ValueError("Cannot convert this formula to MathML")
    return match[1]


def formula(data):
    content = mathml(data)
    out = io.BytesIO()
    with ZipFile(out, "w", compression=ZIP_DEFLATED) as z:
        z.writestr("mimetype", ODF, compress_type=ZIP_STORED)
        z.writestr("content.xml", content)
        z.writestr("META-INF/manifest.xml", f"""<?xml version="1.0" encoding="UTF-8"?>
<manifest:manifest xmlns:manifest="urn:oasis:names:tc:opendocument:xmlns:manifest:1.0" manifest:version="1.2">
<manifest:file-entry manifest:full-path="/" manifest:media-type="{ODF}" manifest:version="1.2"/>
<manifest:file-entry manifest:full-path="content.xml" manifest:media-type="text/xml"/>
</manifest:manifest>""")
    return out.getvalue()


def check_package(data, fmt):
    with ZipFile(io.BytesIO(data)) as z:
        entries = z.infolist()
        names = set(z.namelist())
        required = "content.xml" if fmt == "odt" else "word/document.xml"
        if required not in names or len(entries) > 2048 or len(entries) != len(names):
            raise ValueError("Invalid document archive")
        if sum(e.file_size for e in entries) > 48 * 1024 * 1024:
            raise ValueError("Document archive too large")
        for e in entries:
            name = e.filename.lower()
            if (e.flag_bits & 1 or e.compress_type not in (ZIP_STORED, ZIP_DEFLATED)
                    or name.startswith("/") or "\\" in name or ".." in PurePosixPath(name).parts
                    or name.startswith(("basic/", "scripts/")) or "vbaproject" in name):
                raise ValueError("Unsupported document archive")


def safe_node(node):
    # No includes, raw markup, filters, local media or conversion programs.
    # Preserve image captions and link labels when importing office files.
    kind = node.get("t")
    if kind in ("RawInline", "RawBlock"):
        return {"t": "Str", "c": ""} if kind == "RawInline" else {"t": "Para", "c": []}
    if kind in ("Image", "Link"):
        _, label, (url, _) = node["c"]
        if kind == "Image" or not re.match(r"^(?:https?://|mailto:|#)", url, re.I):
            return {"t": "Span", "c": [["", [], []], label]}
    return node


def convert(data, source, target):
    if source == "tex" and target in ("mathml", "odf"):
        return formula(data) if target == "odf" else mathml(data)
    if target not in OUTPUTS or target == source:
        raise ValueError("Unsupported destination format")
    if source == "org-html":
        # Rev's HTML body already contains the visible title and author.
        data = re.sub(rb"\A<!doctype html>\s*<html><head>.*?</head><body>", b"", data, count=1, flags=re.S)
        reader = "html+tex_math_dollars+tex_math_single_backslash-raw_html"
    elif source in ("docx", "odt"):
        check_package(data, source)
        tree = json.loads(pandoc(data, source, "json"), object_hook=safe_node)
        tree["meta"] = {}
        data, reader = json.dumps(tree, ensure_ascii=False).encode(), "json"
    else:
        raise ValueError("Unsupported input format")
    options = ("--standalone", "--metadata=pagetitle:Document") if target == "html" else ()
    output = pandoc(data, reader, OUTPUTS[target], *options)
    if target in ("odt", "docx"):
        check_package(output, target)
    return output


if __name__ == "__main__":
    try:
        source, target = sys.argv[1:]
        data = sys.stdin.buffer.read(LIMIT + 1)
        if len(data) > LIMIT:
            raise ValueError("Document too large")
        result = convert(data, source, target)
    except (ValueError, subprocess.TimeoutExpired) as e:
        sys.stdout.buffer.write(b"ERROR " + str(e).encode()[:240])
    except Exception:
        sys.stdout.buffer.write(b"ERROR Invalid or unsupported document")
    else:
        sys.stdout.buffer.write(b"ORG1" + result)
