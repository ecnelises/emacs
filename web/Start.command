#!/bin/sh
# SPDX-License-Identifier: GPL-3.0-or-later
set -eu
cd "$(dirname "$0")/.."
if [ ! -f out/web/engine.wasm ]; then
  echo 'Build Rev Web first. See scheme/WEB.md.'
  exit 1
fi
exec python3 web/serve.py --open
