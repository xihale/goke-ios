#!/usr/bin/env python3
"""Unit tests for scripts/check_adapters_drift.py."""

from __future__ import annotations

import io
import os
import subprocess
import sys
import tempfile
import unittest
from contextlib import redirect_stdout
from pathlib import Path
from unittest import mock

SCRIPT_DIR = Path(__file__).resolve().parent
if str(SCRIPT_DIR) not in sys.path:
    sys.path.insert(0, str(SCRIPT_DIR))

import check_adapters_drift  # noqa: E402


def _git(repo: Path, *args: str) -> str:
    env = os.environ.copy()
    env.setdefault("GIT_AUTHOR_NAME", "Test User")
    env.setdefault("GIT_AUTHOR_EMAIL", "test@example.com")
    env.setdefault("GIT_COMMITTER_NAME", "Test User")
    env.setdefault("GIT_COMMITTER_EMAIL", "test@example.com")
    proc = subprocess.run(
        ["git", "-C", str(repo), *args],
        check=True,
        capture_output=True,
        text=True,
        env=env,
    )
    return proc.stdout.strip()


def _commit_file(repo: Path, rel_path: str, content: str, message: str) -> str:
    target = repo / rel_path
    target.parent.mkdir(parents=True, exist_ok=True)
    target.write_text(content, encoding="utf-8")
    _git(repo, "add", rel_path)
    _git(repo, "commit", "-m", message)
    return _git(repo, "rev-parse", "HEAD")


class CheckAdaptersDriftTest(unittest.TestCase):
    def _create_repo(self, tmp_dir: str) -> tuple[Path, str, str]:
        repo = Path(tmp_dir) / "adapters"
        repo.mkdir()
        _git(repo, "init", "-b", "main")
        base_sha = _commit_file(repo, "ios/Base.swift", "// base\n", "init ios")
        _commit_file(repo, "android/App.kt", "// android\n", "android change")
        _commit_file(repo, "ios/Fix.swift", "// fix\n", "ios fix 1")
        head_sha = _commit_file(repo, "ios/Fix2.swift", "// fix2\n", "ios fix 2")
        _git(repo, "update-ref", "refs/remotes/origin/main", head_sha)
        return repo, base_sha, head_sha

    def test_lagging_pin_emits_warning_and_step_summary(self) -> None:
        with tempfile.TemporaryDirectory() as tmp_dir:
            repo, base_sha, head_sha = self._create_repo(tmp_dir)
            summary_file = Path(tmp_dir) / "summary.md"
            stdout = io.StringIO()
            with (
                mock.patch.dict(os.environ, {"GITHUB_STEP_SUMMARY": str(summary_file)}),
                redirect_stdout(stdout),
            ):
                code = check_adapters_drift.main(
                    ["--adapters-dir", str(repo), "--pinned-sha", base_sha]
                )

            self.assertEqual(code, 0)
            output = stdout.getvalue()
            self.assertIn("::warning::", output)
            self.assertIn("lags 3 commit(s)", output)
            self.assertIn("2 ios/ commit(s)", output)

            summary = summary_file.read_text(encoding="utf-8")
            self.assertIn("### Adapters Pin Drift Warning", summary)
            self.assertIn(f"- Pinned SHA: `{base_sha}`", summary)
            self.assertIn(f"- `origin/main` SHA: `{head_sha}`", summary)
            self.assertIn("- Total commits behind: `3`", summary)
            self.assertIn("- `ios/` commits behind: `2`", summary)
            self.assertIn("ios fix 2", summary)
            self.assertIn("ios fix 1", summary)

    def test_up_to_date_pin_emits_no_warning(self) -> None:
        with tempfile.TemporaryDirectory() as tmp_dir:
            repo, _base_sha, head_sha = self._create_repo(tmp_dir)
            summary_file = Path(tmp_dir) / "summary.md"
            stdout = io.StringIO()
            with (
                mock.patch.dict(os.environ, {"GITHUB_STEP_SUMMARY": str(summary_file)}),
                redirect_stdout(stdout),
            ):
                code = check_adapters_drift.main(
                    ["--adapters-dir", str(repo), "--pinned-sha", head_sha]
                )

            self.assertEqual(code, 0)
            output = stdout.getvalue()
            self.assertNotIn("::warning::", output)
            self.assertIn("up to date", output)
            self.assertFalse(summary_file.exists())

    def test_non_ios_only_lag_reports_zero_ios_commits(self) -> None:
        with tempfile.TemporaryDirectory() as tmp_dir:
            repo = Path(tmp_dir) / "adapters"
            repo.mkdir()
            _git(repo, "init", "-b", "main")
            base_sha = _commit_file(repo, "ios/Base.swift", "// base\n", "init")
            head_sha = _commit_file(repo, "android/Only.kt", "// android\n", "android only")
            _git(repo, "update-ref", "refs/remotes/origin/main", head_sha)

            report = check_adapters_drift.compute_drift(repo, base_sha)
            assert report is not None
            self.assertEqual(report.total_behind, 1)
            self.assertEqual(report.ios_behind, 0)
            self.assertEqual(report.recent_ios_commits, ())

    def test_missing_adapters_dir_exits_zero_without_warning(self) -> None:
        with tempfile.TemporaryDirectory() as tmp_dir:
            missing_dir = Path(tmp_dir) / "missing"
            stdout = io.StringIO()
            with redirect_stdout(stdout):
                code = check_adapters_drift.main(
                    [
                        "--adapters-dir",
                        str(missing_dir),
                        "--pinned-sha",
                        "4a6578700aebf578b27d734343f54b9d5ec7a0f6",
                    ]
                )
            self.assertEqual(code, 0)
            self.assertNotIn("::warning::", stdout.getvalue())
            self.assertIn("Skipping adapters drift check", stdout.getvalue())

    def test_missing_origin_main_exits_zero(self) -> None:
        with tempfile.TemporaryDirectory() as tmp_dir:
            repo = Path(tmp_dir) / "adapters"
            repo.mkdir()
            _git(repo, "init", "-b", "main")
            sha = _commit_file(repo, "ios/Base.swift", "// base\n", "init")

            stdout = io.StringIO()
            with redirect_stdout(stdout):
                code = check_adapters_drift.main(["--adapters-dir", str(repo), "--pinned-sha", sha])
            self.assertEqual(code, 0)
            self.assertNotIn("::warning::", stdout.getvalue())


if __name__ == "__main__":
    unittest.main()
