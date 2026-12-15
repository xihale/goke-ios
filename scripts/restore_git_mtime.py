#!/usr/bin/env python3
"""Restore git commit timestamps (mtime) on tracked files in one or more directories.

GitHub Actions `actions/checkout` writes every checked-out file with `mtime = now()`,
which defeats mtime-based incremental build caches such as SwiftPM `.build` and Xcode
`DerivedData`. Setting each tracked file's mtime to its last commit timestamp lets
incremental builds skip unchanged sources when a cache is restored.
"""

from __future__ import annotations

import argparse
import os
import subprocess
import sys
from pathlib import Path


def restore_repo_mtimes(repo_dir: Path, paths: list[str] | None = None) -> int:
    if not (repo_dir / ".git").exists():
        return 0

    ls_cmd = ["git", "ls-files", "-z"]
    if paths:
        ls_cmd.extend(["--", *paths])
    tracked_raw = subprocess.check_output(ls_cmd, cwd=repo_dir)
    tracked = {p.decode("utf-8", errors="surrogateescape") for p in tracked_raw.split(b"\0") if p}
    if not tracked:
        return 0

    log_cmd = ["git", "log", "--format=%ct", "--name-only", "-z", "--no-renames"]
    if paths:
        log_cmd.extend(["--", *paths])
    proc = subprocess.Popen(log_cmd, cwd=repo_dir, stdout=subprocess.PIPE)
    assert proc.stdout is not None
    data = proc.stdout.read()
    proc.wait()

    updated = 0
    current_ts: int | None = None
    remaining = set(tracked)

    for token_bytes in data.split(b"\0"):
        if not remaining:
            break
        if not token_bytes:
            continue
        # Commit timestamps are emitted as "<digits>\n<first_file>" or standalone "<digits>"
        if b"\n" in token_bytes:
            parts = token_bytes.split(b"\n")
            for part in parts:
                if not part:
                    continue
                if part.isdigit():
                    current_ts = int(part)
                else:
                    rel = part.decode("utf-8", errors="surrogateescape")
                    if current_ts is not None and rel in remaining:
                        target = repo_dir / rel
                        if target.is_file() and not target.is_symlink():
                            os.utime(target, (current_ts, current_ts))
                            updated += 1
                        remaining.discard(rel)
        elif token_bytes.isdigit():
            current_ts = int(token_bytes)
        else:
            rel = token_bytes.decode("utf-8", errors="surrogateescape")
            if current_ts is not None and rel in remaining:
                target = repo_dir / rel
                if target.is_file() and not target.is_symlink():
                    os.utime(target, (current_ts, current_ts))
                    updated += 1
                remaining.discard(rel)

    return updated


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "--repo",
        default=".",
        help="Git repository directory (default: current directory)",
    )
    parser.add_argument(
        "paths",
        nargs="*",
        help="Optional pathspecs inside --repo to restrict mtime restoration",
    )
    args = parser.parse_args()
    repo_dir = Path(args.repo).resolve()
    count = restore_repo_mtimes(repo_dir, args.paths or None)
    print(f"Restored git mtime for {count} files in {repo_dir}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
