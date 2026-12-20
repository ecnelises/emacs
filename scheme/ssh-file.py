# SPDX-License-Identifier: GPL-3.0-or-later
"""Single request over OpenSSH, executed with python3 -I on the remote host."""
import os
import stat
import sys
import tempfile

LIMIT = 4 * 1024 * 1024


def snapshot(path, writing):
    fd = os.open(path, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
    with os.fdopen(fd, "rb") as f:
        st = os.fstat(fd)
        if not stat.S_ISREG(st.st_mode) or st.st_size > LIMIT:
            raise ValueError()
        if writing and (st.st_nlink != 1 or st.st_uid != os.geteuid()
                        or not st.st_mode & stat.S_IWUSR or st.st_mode & 0o7000):
            raise ValueError()
        data = f.read(LIMIT + 1)
        if len(data) != st.st_size or b"\0" in data:
            raise ValueError()
        data.decode("utf-8")
        return st, data


def write(path, previous, data):
    st, disk = snapshot(path, True)
    if disk != previous:
        return b"conflict"
    data.decode("utf-8")
    if len(data) > LIMIT or b"\0" in data:
        raise ValueError()
    # Stage beside the file. A dropped request must not truncate the target.
    fd, tmp = tempfile.mkstemp(prefix=".chez-write-", dir=os.path.dirname(path))
    try:
        with os.fdopen(fd, "wb") as f:
            f.write(data)
            f.flush()
            if os.fstat(fd).st_gid != st.st_gid:
                os.fchown(fd, -1, st.st_gid)
            os.fchmod(fd, stat.S_IMODE(st.st_mode))
            os.fsync(fd)
        current, contents = snapshot(path, True)
        if (contents != previous or not os.path.samestat(st, current)
                or st.st_ctime_ns != current.st_ctime_ns):
            return b"conflict"
        os.replace(tmp, path)
        tmp = None
        return b"saved"
    finally:
        if tmp is not None:
            os.unlink(tmp)


def request():
    stream = sys.stdin.buffer
    op, a, b, c = stream.readline(96).split()
    n, old, size = int(a), int(b), int(c)
    if not (0 < n <= 4096 and 0 <= old <= LIMIT and 0 <= size <= LIMIT):
        raise ValueError()
    # Require the entire frame and EOF before opening a path for writing.
    body = stream.read(n + old + size + 1)
    if len(body) != n + old + size:
        raise ValueError()
    path = body[:n].decode("utf-8")
    if not os.path.isabs(path):
        raise ValueError()
    if op == b"get" and old == size == 0:
        return b"file\n" + snapshot(path, False)[1]
    if op == b"put":
        return write(path, body[n:n+old], body[n+old:])
    raise ValueError()


try:
    sys.stdout.buffer.write(b"CHEZ1 " + request())
except (OSError, ValueError):
    sys.stdout.buffer.write(b"CHEZ1 refused")
