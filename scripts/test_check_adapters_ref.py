#!/usr/bin/env python3
"""Unit tests for scripts/check_adapters_ref.py."""

from __future__ import annotations

import io
import sys
import tempfile
import unittest
from contextlib import redirect_stderr, redirect_stdout
from pathlib import Path

SCRIPT_DIR = Path(__file__).resolve().parent
if str(SCRIPT_DIR) not in sys.path:
    sys.path.insert(0, str(SCRIPT_DIR))

import check_adapters_ref  # noqa: E402

VALID_SHA = "4a6578700aebf578b27d734343f54b9d5ec7a0f6"


class CheckAdaptersRefTest(unittest.TestCase):
    def _write_ref(self, tmp_dir: str, content: str | bytes, name: str = ".adapters-ref") -> Path:
        path = Path(tmp_dir) / name
        if isinstance(content, bytes):
            path.write_bytes(content)
        else:
            path.write_text(content, encoding="utf-8")
        return path

    def test_valid_sha(self) -> None:
        with tempfile.TemporaryDirectory() as tmp_dir:
            ref = self._write_ref(tmp_dir, f"{VALID_SHA}\n")
            self.assertEqual(check_adapters_ref.validate_adapters_ref(ref), VALID_SHA)

    def test_valid_sha_with_crlf_and_surrounding_whitespace(self) -> None:
        with tempfile.TemporaryDirectory() as tmp_dir:
            ref = self._write_ref(tmp_dir, f"\r\n  \t {VALID_SHA} \t \r\n   \r\n")
            self.assertEqual(check_adapters_ref.validate_adapters_ref(ref), VALID_SHA)

    def test_missing_file_raises(self) -> None:
        with tempfile.TemporaryDirectory() as tmp_dir:
            ref = Path(tmp_dir) / ".adapters-ref"
            with self.assertRaisesRegex(ValueError, "Missing .adapters-ref"):
                check_adapters_ref.validate_adapters_ref(ref)

    def test_directory_path_raises(self) -> None:
        with (
            tempfile.TemporaryDirectory() as tmp_dir,
            self.assertRaisesRegex(ValueError, "Missing"),
        ):
            check_adapters_ref.validate_adapters_ref(Path(tmp_dir))

    def test_empty_file_raises(self) -> None:
        with tempfile.TemporaryDirectory() as tmp_dir:
            ref = self._write_ref(tmp_dir, "")
            with self.assertRaisesRegex(ValueError, "found 0 non-empty line"):
                check_adapters_ref.validate_adapters_ref(ref)

    def test_whitespace_only_file_raises(self) -> None:
        with tempfile.TemporaryDirectory() as tmp_dir:
            ref = self._write_ref(tmp_dir, "   \r\n\t\n  ")
            with self.assertRaisesRegex(ValueError, "found 0 non-empty line"):
                check_adapters_ref.validate_adapters_ref(ref)

    def test_multiline_file_raises(self) -> None:
        with tempfile.TemporaryDirectory() as tmp_dir:
            ref = self._write_ref(tmp_dir, f"{VALID_SHA}\n{VALID_SHA}\n")
            with self.assertRaisesRegex(ValueError, "found 2 non-empty line"):
                check_adapters_ref.validate_adapters_ref(ref)

    def test_short_sha_raises(self) -> None:
        with tempfile.TemporaryDirectory() as tmp_dir:
            ref = self._write_ref(tmp_dir, VALID_SHA[:7] + "\n")
            with self.assertRaisesRegex(ValueError, "40-character lowercase hex SHA"):
                check_adapters_ref.validate_adapters_ref(ref)

    def test_too_long_sha_raises(self) -> None:
        with tempfile.TemporaryDirectory() as tmp_dir:
            ref = self._write_ref(tmp_dir, f"{VALID_SHA}a\n")
            with self.assertRaisesRegex(ValueError, "40-character lowercase hex SHA"):
                check_adapters_ref.validate_adapters_ref(ref)

    def test_uppercase_sha_raises(self) -> None:
        with tempfile.TemporaryDirectory() as tmp_dir:
            ref = self._write_ref(tmp_dir, VALID_SHA.upper() + "\n")
            with self.assertRaisesRegex(ValueError, "40-character lowercase hex SHA"):
                check_adapters_ref.validate_adapters_ref(ref)

    def test_non_hex_sha_raises(self) -> None:
        with tempfile.TemporaryDirectory() as tmp_dir:
            ref = self._write_ref(tmp_dir, "g" * 40 + "\n")
            with self.assertRaisesRegex(ValueError, "40-character lowercase hex SHA"):
                check_adapters_ref.validate_adapters_ref(ref)

    def test_invalid_utf8_raises(self) -> None:
        with tempfile.TemporaryDirectory() as tmp_dir:
            ref = self._write_ref(tmp_dir, b"\xff\xfe\xfd")
            with self.assertRaisesRegex(ValueError, "Unable to read"):
                check_adapters_ref.validate_adapters_ref(ref)

    def test_main_success_prints_sha(self) -> None:
        with tempfile.TemporaryDirectory() as tmp_dir:
            ref = self._write_ref(tmp_dir, f"{VALID_SHA}\n")
            stdout = io.StringIO()
            stderr = io.StringIO()
            with redirect_stdout(stdout), redirect_stderr(stderr):
                code = check_adapters_ref.main([str(ref)])
            self.assertEqual(code, 0)
            self.assertIn(VALID_SHA, stdout.getvalue())
            self.assertEqual(stderr.getvalue(), "")

    def test_main_print_sha_outputs_raw_sha(self) -> None:
        with tempfile.TemporaryDirectory() as tmp_dir:
            ref = self._write_ref(tmp_dir, f"{VALID_SHA}\n")
            stdout = io.StringIO()
            stderr = io.StringIO()
            with redirect_stdout(stdout), redirect_stderr(stderr):
                code = check_adapters_ref.main(["--print-sha", str(ref)])
            self.assertEqual(code, 0)
            self.assertEqual(stdout.getvalue().strip(), VALID_SHA)
            self.assertEqual(stderr.getvalue(), "")

    def test_main_sha_flag_validates_raw_sha(self) -> None:
        stdout = io.StringIO()
        stderr = io.StringIO()
        with redirect_stdout(stdout), redirect_stderr(stderr):
            code = check_adapters_ref.main(["--sha", f" {VALID_SHA}\r\n", "--print-sha"])
        self.assertEqual(code, 0)
        self.assertEqual(stdout.getvalue().strip(), VALID_SHA)
        self.assertEqual(stderr.getvalue(), "")

    def test_main_sha_flag_rejects_invalid_sha(self) -> None:
        stdout = io.StringIO()
        stderr = io.StringIO()
        with redirect_stdout(stdout), redirect_stderr(stderr):
            code = check_adapters_ref.main(["--sha", VALID_SHA.upper()])
        self.assertEqual(code, 1)
        self.assertEqual(stdout.getvalue(), "")
        self.assertIn("::error::", stderr.getvalue())

    def test_main_failure_exits_nonzero(self) -> None:
        with tempfile.TemporaryDirectory() as tmp_dir:
            ref = self._write_ref(tmp_dir, "not-a-sha\n")
            stdout = io.StringIO()
            stderr = io.StringIO()
            with redirect_stdout(stdout), redirect_stderr(stderr):
                code = check_adapters_ref.main([str(ref)])
            self.assertEqual(code, 1)
            self.assertEqual(stdout.getvalue(), "")
            self.assertIn("::error::", stderr.getvalue())

    def test_repo_adapters_ref_is_valid(self) -> None:
        stdout = io.StringIO()
        stderr = io.StringIO()
        with redirect_stdout(stdout), redirect_stderr(stderr):
            code = check_adapters_ref.main([])
        self.assertEqual(code, 0, msg=stderr.getvalue())
        self.assertRegex(stdout.getvalue().strip(), r"[0-9a-f]{40}$")


if __name__ == "__main__":
    unittest.main()
