# SPDX-License-Identifier: GPL-3.0-or-later
"""Opt-in macOS test. Use only newly created, bounded disk images."""
from contextlib import contextmanager
import errno
import os
from pathlib import Path
import plistlib
import shutil
import subprocess
import sys
from tempfile import TemporaryDirectory


editor, share = (Path(p).resolve(strict=True) for p in sys.argv[1:])
probe = Path(__file__).with_name("save-failures.scm").resolve()
mib = 1024 ** 2


def plist(*args):
    return plistlib.loads(subprocess.check_output(args))


@contextmanager
def isolated(root, quota):
    image = root / "test.sparseimage"
    base = root / "base"
    # A 128 MiB APFS container only permits a single volume.
    subprocess.run(["hdiutil", "create", "-size", "2g" if quota else "128m", "-type", "SPARSE",
                    "-fs", "APFS", "-volname", "RevSaveTest", image], check=True)
    info = plist("hdiutil", "attach", "-plist", "-noautoopen", "-nobrowse", "-mountpoint", base, image)
    device = info["system-entities"][0]["dev-entry"]
    try:
        if not base.is_mount() or not any(e.get("mount-point") == str(base) for e in info["system-entities"]):
            raise RuntimeError("Expected a private image mount")
        vol = base
        if quota:
            container = plist("diskutil", "info", "-plist", base)["APFSContainerReference"]
            name = "RevQuota-" + root.name
            subprocess.run(["diskutil", "apfs", "addVolume", container, "APFS", name, "-quota", "32m"],
                           check=True)
            vol = Path("/Volumes") / name
            if plist("diskutil", "info", "-plist", vol)["APFSContainerReference"] != container:
                raise RuntimeError("Unexpected quota volume")
        if not vol.is_mount() or shutil.disk_usage(vol).total > (32 if quota else 128) * mib:
            raise RuntimeError("Refusing to fill an unbounded filesystem")
        with TemporaryDirectory(dir=vol) as tmp:
            yield Path(tmp)
    finally:
        subprocess.run(["hdiutil", "detach", device], check=True)


def exercise(root, volume, target):
    with TemporaryDirectory(dir=root) as tmp, TemporaryDirectory(dir=volume) as small:
        home = Path(tmp)
        (home / "small").symlink_to(small)
        state = (home if target == "files" else Path(small)) / "state"
        env = dict(os.environ, HOME=tmp, XDG_CONFIG_HOME=tmp, CHEZ_EDITOR_STATE=str(state))

        def run(phase):
            subprocess.run([editor, "--script", probe, share, home, phase, "1048576"],
                           env=env, check=True, timeout=60)

        pad = Path(small) / "pad"
        # Leave enough room to establish the original and first checkpoint.
        with pad.open("xb", buffering=0) as out:
            try:
                for _ in range(132):
                    out.write(b"x" * mib)
                raise RuntimeError("Image did not fill")
            except OSError as error:
                if error.errno != errno.ENOSPC or out.tell() < 2 * mib:
                    raise
                out.truncate(out.tell() - mib)
        run(target)
        if target == "files":
            run("full-exit")
            pad.unlink()
            run("full-restart")


for quota in (False, True):
    with TemporaryDirectory(prefix="rev-") as tmp:
        root = Path(tmp).resolve()
        with isolated(root, quota) as volume:
            for target in ("files", "drafts", "both"):
                exercise(root, volume, target)
