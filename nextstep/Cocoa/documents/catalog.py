# SPDX-License-Identifier: GPL-3.0-or-later
"""Generate macOS document resources without changing system file associations."""
from pathlib import Path
import shutil
import subprocess

ASSETS = Path(__file__).resolve().parent


def add_documents(info, resources):
    imports = []
    identifiers = set()
    extensions = set()
    entries = []
    for line in (ASSETS / "types.txt").read_text(encoding="utf8").splitlines():
        if not line or line.startswith("#"):
            continue
        name, suffixes, types, _, _ = line.split("|")
        suffixes = suffixes.split()
        key = suffixes[0]
        ids = types.split() if types != "-" else [info["CFBundleIdentifier"] + ".source." + key]
        if extensions.intersection(suffixes) or identifiers.intersection(ids):
            raise ValueError("Duplicate document type: " + name)
        extensions.update(suffixes)
        identifiers.update(ids)
        icon = "Source-" + key + ".icns"
        entries.append({
            "CFBundleTypeName": name,
            "CFBundleTypeRole": "Editor",
            "LSHandlerRank": "Alternate",
            "LSItemContentTypes": ids,
            "CFBundleTypeIconFile": icon,
        })
        # Use existing system declarations unchanged. Provide a fallback
        # for third-party types when their defining app isn't installed.
        primary = ids[0]
        if not primary.startswith(("public.", "com.apple.")):
            imports.append({
                "UTTypeIdentifier": primary,
                "UTTypeDescription": name,
                "UTTypeConformsTo": ["public.source-code" if key not in TEXT else "public.plain-text"],
                "UTTypeTagSpecification": {"public.filename-extension": suffixes},
                "UTTypeIconFile": icon,
            })
    info.setdefault("CFBundleDocumentTypes", [])[:0] = entries
    info.setdefault("UTImportedTypeDeclarations", []).extend(imports)
    shutil.copyfile(ASSETS / "Seti-LICENSE.txt", resources / "Seti-LICENSE.txt")
    subprocess.run(["/usr/bin/xcrun", "swift", ASSETS / "render.swift", resources], check=True)
    for entry in entries:
        if not (resources / entry["CFBundleTypeIconFile"]).is_file():
            raise RuntimeError("Missing icon for " + entry["CFBundleTypeName"])


TEXT = set("jsonc json5 jsonl ini conf env properties gitignore gitattributes editorconfig "
           "md mdx org rst bib tex texi gitconfig dockerignore npmrc eslintrc prettierrc".split())
