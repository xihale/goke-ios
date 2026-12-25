#!/usr/bin/env python3
"""Sync ios/project.yml with the optional private adapters package.

`adapters/ios/GokeAdapters` is a private package checked out only when
credentials are available (repo secret ADAPTERS_SSH_KEY / release
environment). When present, Xcode requires the app target to declare the
`GokeAdapters` product it links transitively through `GokeAdapterLoader`;
otherwise the build fails with
`Missing package product 'GokeAdapters' (in target 'GokeApp')`.
When absent, any stale declaration must be removed so open-source builds
still generate.

Idempotent; text-anchored edits; exits non-zero on structural drift.
Run before `xcodegen generate` in CI.
"""

from __future__ import annotations

import argparse
import sys
from pathlib import Path

PKG_ANCHOR = "  GokeAdapterLoader:\n    path: GokeAdapterLoader\n"
PKG_BLOCK = "  GokeAdapters:\n    path: ../adapters/ios/GokeAdapters\n"
DEP_ANCHOR = "      - package: GokeAdapterLoader\n        product: GokeAdapterLoader\n"
DEP_BLOCK = "      - package: GokeAdapters\n        product: GokeAdapters\n"


def ensure(text: str, anchor: str, block: str, project: Path) -> str:
    if block in text:
        return text
    if anchor not in text:
        print(
            f"error: anchor not found in {project}; project.yml structure "
            f"changed, update {Path(__file__).name}:\n{anchor}",
            file=sys.stderr,
        )
        sys.exit(2)
    return text.replace(anchor, anchor + block, 1)


def remove(text: str, block: str) -> str:
    return text.replace(block, "", 1) if block in text else text


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--project", default="ios/project.yml")
    parser.add_argument(
        "--adapters-manifest",
        default="adapters/ios/GokeAdapters/Package.swift",
    )
    args = parser.parse_args()

    project = Path(args.project)
    text = project.read_text(encoding="utf-8")
    original = text
    has_adapters = Path(args.adapters_manifest).is_file()

    if has_adapters:
        text = ensure(text, PKG_ANCHOR, PKG_BLOCK, project)
        text = ensure(text, DEP_ANCHOR, DEP_BLOCK, project)
    else:
        text = remove(text, PKG_BLOCK)
        text = remove(text, DEP_BLOCK)

    if text != original:
        project.write_text(text, encoding="utf-8")
        state = "declared" if has_adapters else "removed"
        print(f"sync_private_adapters_project: GokeAdapters {state} in {project}")
    else:
        state = "present" if has_adapters else "absent"
        print(f"sync_private_adapters_project: no change (private adapters {state})")
    return 0


if __name__ == "__main__":
    sys.exit(main())
