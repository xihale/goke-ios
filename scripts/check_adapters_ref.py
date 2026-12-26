#!/usr/bin/env python3
"""Validate .adapters-ref against the strict 40-character lowercase hex SHA format.

Mirrors the validation rules in .github/workflows/ios.yml and
.github/workflows/ios-release.yml so malformed xihale/goke-adapters commit pins
fail fast locally and in CI before release.
"""

from __future__ import annotations

import argparse
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
DEFAULT_ADAPTERS_REF = ROOT / ".adapters-ref"
SHA_RE = re.compile(r"[0-9a-f]{40}")


def validate_sha(raw_sha: str, source: str = ".adapters-ref") -> str:
    """Validate that *raw_sha* is a single strict 40-char lowercase hex SHA."""
    normalized = raw_sha.replace("\r", "").strip()
    if "\n" in normalized or SHA_RE.fullmatch(normalized) is None:
        raise ValueError(
            f"Invalid adapters commit SHA in {source}: expected a strict 40-character "
            f"lowercase hex SHA (^[0-9a-f]{{40}}$), got {normalized!r}."
        )
    return normalized


def validate_adapters_ref(path: Path = DEFAULT_ADAPTERS_REF) -> str:
    """Validate that *path* exists and contains a single 40-char lowercase hex SHA."""
    if not path.is_file():
        raise ValueError(
            f"Missing {path.name} at {path}. Commit a 40-character lowercase hex "
            "xihale/goke-adapters commit SHA."
        )

    try:
        content = path.read_text(encoding="utf-8")
    except (OSError, UnicodeDecodeError) as exc:
        raise ValueError(f"Unable to read {path}: {exc}") from exc

    non_empty_lines = [
        stripped
        for raw_line in content.replace("\r", "").split("\n")
        if (stripped := raw_line.strip())
    ]

    if len(non_empty_lines) != 1:
        raise ValueError(
            f"Invalid {path.name}: expected exactly one 40-character lowercase hex commit SHA, "
            f"found {len(non_empty_lines)} non-empty line(s)."
        )

    return validate_sha(non_empty_lines[0], source=path.name)


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(
        description="Validate .adapters-ref contains a strict 40-character lowercase hex SHA."
    )
    parser.add_argument(
        "path",
        nargs="?",
        type=Path,
        default=DEFAULT_ADAPTERS_REF,
        help="Path to .adapters-ref (default: repository root .adapters-ref)",
    )
    parser.add_argument(
        "--sha",
        help="Validate a raw commit SHA string directly instead of reading a file.",
    )
    parser.add_argument(
        "--print-sha",
        action="store_true",
        help="Print only the validated 40-character SHA to stdout.",
    )
    args = parser.parse_args(argv)

    try:
        if args.sha is not None:
            sha = validate_sha(args.sha, source="--sha")
            source = "--sha"
        else:
            sha = validate_adapters_ref(args.path)
            source = args.path.name
    except ValueError as exc:
        print(f"::error::{exc}", file=sys.stderr)
        return 1

    if args.print_sha:
        print(sha)
    else:
        print(f"Resolved xihale/goke-adapters SHA from {source}: {sha}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
