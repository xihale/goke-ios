#!/usr/bin/env python3
"""Check whether goke-ios/.adapters-ref lags behind xihale/goke-adapters origin/main.

This script is intentionally non-blocking (always exits 0) so unrelated PRs and
historical ios-v* tag rebuilds never fail due to adapter pin drift. Whenever the
pinned commit lags behind origin/main, it emits a GitHub Actions ::warning::
annotation and appends a Markdown summary to $GITHUB_STEP_SUMMARY.
"""

from __future__ import annotations

import argparse
import os
import subprocess
import sys
from dataclasses import dataclass
from pathlib import Path

SCRIPT_DIR = Path(__file__).resolve().parent
if str(SCRIPT_DIR) not in sys.path:
    sys.path.insert(0, str(SCRIPT_DIR))

from check_adapters_ref import DEFAULT_ADAPTERS_REF, validate_adapters_ref, validate_sha  # noqa: E402

DEFAULT_ADAPTERS_DIR = SCRIPT_DIR.parent / "adapters"
DEFAULT_TARGET_REF = "origin/main"
DEFAULT_SUBPATH = "ios/"
MAX_RECENT_COMMITS = 10


@dataclass(frozen=True)
class DriftReport:
    pinned_sha: str
    target_sha: str
    target_ref: str
    total_behind: int
    ios_behind: int
    recent_ios_commits: tuple[str, ...] = ()


def _run_git(adapters_dir: Path, *args: str) -> subprocess.CompletedProcess[str]:
    return subprocess.run(
        ["git", "-C", str(adapters_dir), *args],
        check=False,
        capture_output=True,
        text=True,
    )


def compute_drift(
    adapters_dir: Path,
    pinned_sha: str,
    target_ref: str = DEFAULT_TARGET_REF,
    subpath: str = DEFAULT_SUBPATH,
) -> DriftReport | None:
    """Compare *pinned_sha* against *target_ref* in *adapters_dir*.

    Returns None when the repository or refs are unavailable.
    """
    if not adapters_dir.is_dir():
        return None

    target_proc = _run_git(adapters_dir, "rev-parse", "--verify", f"{target_ref}^{{commit}}")
    if target_proc.returncode != 0:
        return None
    target_sha = target_proc.stdout.strip()

    pinned_proc = _run_git(adapters_dir, "cat-file", "-e", f"{pinned_sha}^{{commit}}")
    if pinned_proc.returncode != 0:
        return None

    if pinned_sha == target_sha:
        return DriftReport(
            pinned_sha=pinned_sha,
            target_sha=target_sha,
            target_ref=target_ref,
            total_behind=0,
            ios_behind=0,
        )

    rev_range = f"{pinned_sha}..{target_sha}"
    total_proc = _run_git(adapters_dir, "rev-list", "--count", rev_range)
    ios_proc = _run_git(adapters_dir, "rev-list", "--count", rev_range, "--", subpath)
    if total_proc.returncode != 0 or ios_proc.returncode != 0:
        return None

    total_behind = int(total_proc.stdout.strip())
    ios_behind = int(ios_proc.stdout.strip())

    recent_ios: tuple[str, ...] = ()
    if ios_behind > 0:
        log_proc = _run_git(
            adapters_dir,
            "log",
            "--oneline",
            f"-n{MAX_RECENT_COMMITS}",
            rev_range,
            "--",
            subpath,
        )
        if log_proc.returncode == 0:
            recent_ios = tuple(
                line.strip() for line in log_proc.stdout.splitlines() if line.strip()
            )

    return DriftReport(
        pinned_sha=pinned_sha,
        target_sha=target_sha,
        target_ref=target_ref,
        total_behind=total_behind,
        ios_behind=ios_behind,
        recent_ios_commits=recent_ios,
    )


def format_warning(report: DriftReport) -> str:
    pinned_short = report.pinned_sha[:7]
    target_short = report.target_sha[:7]
    return (
        f"::warning::goke-ios .adapters-ref ({pinned_short}) lags {report.total_behind} "
        f"commit(s) behind xihale/goke-adapters {report.target_ref} ({target_short}), "
        f"including {report.ios_behind} ios/ commit(s)."
    )


def format_step_summary(report: DriftReport) -> str:
    lines = [
        "### Adapters Pin Drift Warning",
        "- Repository: `xihale/goke-adapters`",
        f"- Pinned SHA: `{report.pinned_sha}`",
        f"- `{report.target_ref}` SHA: `{report.target_sha}`",
        f"- Total commits behind: `{report.total_behind}`",
        f"- `ios/` commits behind: `{report.ios_behind}`",
    ]
    if report.recent_ios_commits:
        lines.append("")
        lines.append("Recent pending `ios/` commits:")
        for entry in report.recent_ios_commits:
            lines.append(f"- `{entry}`")
        if report.ios_behind > len(report.recent_ios_commits):
            remaining = report.ios_behind - len(report.recent_ios_commits)
            lines.append(f"- ... and {remaining} more `ios/` commit(s)")
    return "\n".join(lines) + "\n"


def _append_step_summary(markdown: str, summary_path: str | None) -> None:
    if not summary_path:
        return
    with Path(summary_path).open("a", encoding="utf-8") as handle:
        handle.write(markdown)


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(
        description="Warn if .adapters-ref lags behind xihale/goke-adapters origin/main."
    )
    parser.add_argument(
        "--adapters-dir",
        type=Path,
        default=DEFAULT_ADAPTERS_DIR,
        help="Path to checked-out xihale/goke-adapters git repository (default: adapters/)",
    )
    parser.add_argument(
        "--adapters-ref",
        type=Path,
        default=DEFAULT_ADAPTERS_REF,
        help="Path to .adapters-ref file (default: repository root .adapters-ref)",
    )
    parser.add_argument(
        "--pinned-sha",
        help="Explicit 40-character lowercase hex SHA override instead of reading .adapters-ref.",
    )
    parser.add_argument(
        "--target-ref",
        default=DEFAULT_TARGET_REF,
        help=f"Git ref in adapters repository to compare against (default: {DEFAULT_TARGET_REF})",
    )
    args = parser.parse_args(argv)

    try:
        if args.pinned_sha is not None:
            pinned_sha = validate_sha(args.pinned_sha, source="--pinned-sha")
        else:
            pinned_sha = validate_adapters_ref(args.adapters_ref)
    except ValueError as exc:
        print(f"Skipping adapters drift check: {exc}")
        return 0

    report = compute_drift(
        adapters_dir=args.adapters_dir,
        pinned_sha=pinned_sha,
        target_ref=args.target_ref,
    )
    if report is None:
        print(
            f"Skipping adapters drift check: unable to compare {pinned_sha[:7]} against "
            f"{args.target_ref} in {args.adapters_dir}."
        )
        return 0

    if report.total_behind > 0:
        print(format_warning(report))
        _append_step_summary(format_step_summary(report), os.environ.get("GITHUB_STEP_SUMMARY"))
    else:
        print(
            f"xihale/goke-adapters pin {report.pinned_sha[:7]} is up to date with "
            f"{report.target_ref} ({report.target_sha[:7]})."
        )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
