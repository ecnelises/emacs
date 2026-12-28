# SPDX-License-Identifier: GPL-3.0-or-later
"""Launch standalone Chez PTY tests with a private library cache."""
import os
from pathlib import Path
import shutil
import tempfile


def source_command(argv):
    # The first interpreter imports from source. Keep the compiled
    # libraries for later PTYs without writing into the checkout or
    # sharing cached objects with another test run.
    cache = tempfile.TemporaryDirectory(prefix="rev-chez-libraries-")
    script = Path(argv[-2]).resolve()
    scheme = Path(cache.name) / "scheme"
    shutil.copytree(script.parent, scheme,
                    ignore=shutil.ignore_patterns("*.fasl", "__pycache__"))
    command = [argv[0], "--compile-imported-libraries", *argv[1:-2],
               scheme / script.name, argv[-1]]
    return cache, scheme, command


def startup_timeout(command, default):
    # Only a cold source tree pays for compiling every import. Preserve
    # the per-launch bound for the embedded editor and subsequent PTYs.
    if ("--compile-imported-libraries" in command
            and not (Path(command[-2]).parent / "cf" / "tty.fasl").is_file()):
        return int(os.getenv("CHEZ_TEST_COMPILE_TIMEOUT", os.getenv("CHEZ_TEST_STARTUP_TIMEOUT", 45)))
    return int(os.getenv("CHEZ_TEST_STARTUP_TIMEOUT", default))
