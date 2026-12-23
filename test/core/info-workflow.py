# SPDX-License-Identifier: GPL-3.0-or-later
"""Offline manuals, limited gzip decoding, indirect files and Org links."""
import gzip
import os
from pathlib import Path
import tempfile

from editor_pty import editor
from org_upstream import mx

directory, help_here = b"\x08i", b"\x03\x18I"
with tempfile.TemporaryDirectory() as tmp:
    root = Path(tmp)
    docs = root / "manuals"
    docs.mkdir()
    source = root / "manual.org"
    table = "* TODO Plan\n| A | B |\n"
    text = ("This is a test manual.\n"
            "\x1f\nFile: sample.info, Node: Top, Next: Alpha, Up: (dir)\n\n"
            "Documentation\n\n* Menu:\n* Alpha::\n* More: Chinese.\n"
            "\x1f\nFile: sample.info, Node: Alpha, Next: Chinese, Prev: Top, Up: Top\n\n"
            "你好 line, *note More: Chinese.\n"
            "\x1f\nFile: sample.info, Node: Chinese, Prev: Alpha, Up: Top\n\n"
            "测试😀 marker\n\n* Other manual: (split)Part.\n"
            "\x1f\nTag Table:\nNode: Top\x7f41\n")
    (docs / "sample.info.gz").write_bytes(gzip.compress(text.encode()))
    (docs / "split.info").write_bytes(b"\x1f\nIndirect:\nsplit.info-1: 0\nsplit.info-2: 87\n\x1f\nTag Table:\n")
    (docs / "split.info-1").write_bytes(b"\x1f\nFile: split.info, Node: Top, Next: Part, Up: (dir)\n\nTest\n")
    (docs / "split.info-2.gz").write_bytes(gzip.compress(
        b"\x1f\nFile: split.info, Node: Part, Prev: Top, Up: Top\n\nSecond volume\n"))
    (docs / "broken.info").write_bytes(b"\x1f\nIndirect:\n../manual.org: 0\n")
    (docs / "bad.info.gz").write_bytes(gzip.compress(text.encode())[:-6])
    (docs / "big.info.gz").write_bytes(gzip.compress(b"a" * (16 * 1024 * 1024 + 1)))
    with editor(source, table, INFOPATH=str(docs)) as (send, check):
        send(directory, b"Info (dir)Top")
        send(b"\t\r", b"Info (rev)Top")
        send(b"n", b"Info (rev)Daily editor")
        send(b"u", b"Info (rev)Top")
        send(b"dmsample\r", b"Info (sample)Top")
        send(b"\t\r", b"Info (sample)Alpha")
        send(b"\t\r", b"Info (sample)Chinese")
        send(b"p", b"Info (sample)Alpha")
        send(b"smarker\r", b"Info (sample)Chinese")
        send(b"\t\r", b"Info (split)Part")
        send(b"l", b"Info (sample)Chinese")
        send(b"r", b"Info (split)Part")
        send(b"g(sample)Top\r", b"Info (sample)Top")
        send(b"iChinese\r", b"Info (sample)Chinese")
        send(b"g(broken)Top\r", b"Expected numbered manual parts")
        send(b"g(bad)Top\r", b"Cannot read Info manual")
        send(b"g(big)Top\r", b"Manual exceeds 16 MiB")
        send(b"g(../manual.org)Top\r", b"No such installed manual")
        send(b"gBad node\r", b"Node not found")
        send(b"l", b"Info (sample)Top")
        send(b"q", b"Info closed")
        check(b"", table)
        send(b"\x0e" + help_here, b"Info (rev-org)Tables")
        send(b"q", b"Info closed")
        send(b"\x03at", b"Open tasks")
        send(help_here, b"Info (rev-org)Agenda")
        send(b"q", b"Info closed")
    ref = "[[info:sample#Chinese][manual]]\n"
    with editor(source, ref, "(import (cf extensions)) (set-default! 'Info-directory-list '(\""
                + str(docs) + "\"))") as (send, check):
        send(b"\x03\x0f", b"Info (sample)Chinese")
        send(mx("org-store-link"), b"Stored info:sample#Chinese")
        send(b"q", b"Info closed")
        check(b"", ref)

    if "ORG_SOURCE" in os.environ:
        manual = Path(os.environ["ORG_SOURCE"]) / "org.info"
        assert manual.exists() and b"manual is for Org version 9.8." in manual.read_bytes()
        with editor(source, table, INFOPATH=str(manual.parent)) as (send, check):
            send(help_here, b"Info (org)Document Structure")
            send(b"q", b"Info closed")
            send(b"\x0e" + help_here, b"Info (org)Tables")
            send(b"t", b"Info (org)Top")
            send(b"mAgenda Views\r", b"Info (org)Agenda Views")
            send(b"g(org)Working with Source Code\r", b"Info (org)Working with Source Code")
            send(b"q", b"Info closed")
            check(b"", table)
print("Info local guides, gzip and split manuals, navigation, guards, Org context and stored links passed")
