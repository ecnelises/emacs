# SPDX-License-Identifier: GPL-3.0-or-later
"""Optional Linux test. Run with the editor executable and its Scheme directory.

Use a private mount namespace and a tiny tmpfs. No elevated host privileges,
loop devices, system mounts or changes to global resource limits are needed.
"""
import os
from pathlib import Path
import subprocess
import sys
from tempfile import TemporaryDirectory

editor, share = map(Path, sys.argv[1:])
probe = Path(__file__).with_name("save-failures.scm").resolve()
for target in ("files", "drafts", "both"):
    with TemporaryDirectory(prefix="Rev save full ") as temp:
        root = Path(temp)
        volume = root / "small"
        volume.mkdir()
        state = (root if target == "files" else volume) / "state"
        env = dict(os.environ, HOME=temp, XDG_CONFIG_HOME=temp, CHEZ_EDITOR_STATE=str(state))
        subprocess.run([
            "unshare", "--user", "--map-root-user", "--mount", "--propagation", "private",
            "sh", "-ec", 'mount -t tmpfs -o size=64k,nodev,noexec,nosuid,mode=0700 tmpfs "$1"\n'
            'shift\nexec "$@"', "save-test", volume,
            editor.resolve(), "--script", probe, share.resolve(), root, target,
        ], env=env, check=True, timeout=60)
        assert not list(root.rglob("*.chez-*")), "save debris outside the private volume"
