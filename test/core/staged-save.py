# SPDX-License-Identifier: GPL-3.0-or-later
"""Publication rechecks both paths. No delayed save may replace another writer."""
from ctypes import CDLL, c_char_p, c_int, c_size_t
import os
from pathlib import Path
import resource
import signal
from stat import S_IMODE
import subprocess
import sys
from tempfile import TemporaryDirectory

lib = CDLL(sys.argv[1])
prepare = lib.cf_file_prepare
prepare.argtypes = [c_char_p, c_int, c_char_p, c_size_t, c_char_p, c_size_t]
prepare.restype = c_int
publish = lib.cf_file_publish
publish.argtypes = [c_int, c_char_p, c_size_t]
publish.restype = c_int
discard = lib.cf_file_discard
discard.argtypes = [c_int]
discard.restype = None


def stage(path, old, new, mode=1):
    return prepare(bytes(path), mode, old, len(old), new, len(new))


def commit(token, old):
    assert token > 0
    return publish(token, old, len(old))


with TemporaryDirectory() as tmp:
    root = Path(tmp)
    source, other = root / "一", root / "two"
    old, new = b"a\x00b", b"xyz"
    source.write_bytes(old)
    source.chmod(0o640)
    # A short write followed by EFBIG must leave no partially written
    # sibling or destination behind. Only this test process is limited.
    limits = resource.getrlimit(resource.RLIMIT_FSIZE)
    previous = signal.signal(signal.SIGXFSZ, signal.SIG_IGN)
    try:
        resource.setrlimit(resource.RLIMIT_FSIZE, (1024, limits[1]))
        assert stage(source, old, b"x" * 65536) == -4
        assert stage(other, b"", b"x" * 65536, 0) == -4
    finally:
        resource.setrlimit(resource.RLIMIT_FSIZE, limits)
        signal.signal(signal.SIGXFSZ, previous)
    assert source.read_bytes() == old and list(root.iterdir()) == [source]
    assert stage(source, b"bad", new) == 0
    assert stage(source, b"", new, 0) == 0
    for _ in range(100):
        ident = stage(source, old, new)
        assert ident > 0
        discard(ident)
        discard(ident)
        assert commit(ident, old) == -1
    assert list(root.iterdir()) == [source]
    left = stage(source, old, new)
    right = stage(other, b"", new, 0)
    assert source.read_bytes() == old and not other.exists()
    # A separate writer updates one destination and wins the race to
    # create the other while the editor still owns both pending saves.
    subprocess.run([sys.executable, "-c",
                    "from pathlib import Path; import sys; "
                    "Path(sys.argv[1]).write_bytes(b'ext'); "
                    "Path(sys.argv[2]).write_bytes(b'created')",
                    source, other], check=True, timeout=10)
    assert commit(left, old) == 0
    assert commit(right, b"") == 0
    assert source.read_bytes() == b"ext" and other.read_bytes() == b"created"

    source.write_bytes(old)
    ident = stage(source, old, new)
    other.write_bytes(old)
    os.replace(other, source)  # Same bytes, different file identity.
    assert commit(ident, old) == 0 and source.read_bytes() == old
    ident = stage(source, old, new)
    source.unlink()
    assert commit(ident, old) == 0 and not source.exists()

    source.write_bytes(old)
    source.chmod(0o640)
    ident = stage(source, old, new)
    sibling, = (f for f in root.iterdir() if f != source)
    sibling.write_bytes(b"unexpected extra data")
    assert commit(ident, old) == 0 and source.read_bytes() == old
    assert not sibling.exists()
    os.link(source, other)
    assert stage(source, old, new) == -2
    other.unlink()
    ident = stage(source, old, new)
    create = stage(other, b"", b"#!/bin/sh\n", 2)
    assert commit(create, b"") == 1
    assert commit(ident, old) == 1 and commit(ident, old) == -1
    assert S_IMODE(source.stat().st_mode) == 0o640
    assert S_IMODE(other.stat().st_mode) == 0o700
    assert source.read_bytes() == new
    assert set(root.iterdir()) == {source, other}
    print("Delayed writes revalidated content, paths, permissions, exclusive creation and cleanup")
