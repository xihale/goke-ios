#!/usr/bin/env python3
"""Unit tests for AltStore source generation pagination and manifest validation."""

from __future__ import annotations

import copy
import json
import sys
import tempfile
import unittest
from email.message import Message
from pathlib import Path
from typing import Any
from unittest import mock

SCRIPT_DIR = Path(__file__).resolve().parent
REPO_ROOT = SCRIPT_DIR.parent
if str(SCRIPT_DIR) not in sys.path:
    sys.path.insert(0, str(SCRIPT_DIR))

import generate_altstore_source as gen  # noqa: E402
import validate_altstore as validator  # noqa: E402


class _FakeHTTPResponse:
    def __init__(self, payload: Any, link: str | list[str] | None = None) -> None:
        self._body = json.dumps(payload).encode("utf-8")
        self.headers = Message()
        if isinstance(link, list):
            for item in link:
                self.headers.add_header("Link", item)
        elif link is not None:
            self.headers["Link"] = link

    def read(self) -> bytes:
        return self._body

    def __enter__(self) -> _FakeHTTPResponse:
        return self

    def __exit__(self, exc_type: Any, exc: Any, tb: Any) -> bool:
        return False


def _make_release(
    tag: str,
    *,
    ipa_name: str = "app.goke.ios.ipa",
    size: int = 6_000_000,
    published_at: str = "2026-12-20T00:00:00Z",
    draft: bool = False,
) -> dict[str, Any]:
    assets = (
        [
            {
                "name": ipa_name,
                "browser_download_url": (
                    f"https://github.com/xihale/goke/releases/download/{tag}/{ipa_name}"
                ),
                "size": size,
            }
        ]
        if ipa_name
        else []
    )
    return {
        "tag_name": tag,
        "draft": draft,
        "published_at": published_at,
        "body": f"Release notes for {tag}",
        "assets": assets,
    }


def _make_valid_manifest() -> dict[str, Any]:
    return {
        "name": "Goke",
        "identifier": "app.goke.source",
        "apps": [
            {
                "name": "Goke",
                "bundleIdentifier": "app.goke.ios",
                "versions": [
                    {
                        "version": "0.0.1",
                        "buildVersion": "12080",
                        "date": "2026-12-21T10:45:10Z",
                        "localizedDescription": "Test release",
                        "downloadURL": (
                            "https://github.com/xihale/goke-ios/releases/download/"
                            "ios-v0.0.1-beta.8/app.goke.ios.ipa"
                        ),
                        "size": 7111388,
                        "minOSVersion": "17.0",
                    }
                ],
            }
        ],
    }


class TestParseNextLink(unittest.TestCase):
    def test_parses_next_link_among_multiple_relations(self) -> None:
        header = (
            '<https://api.github.com/repos/xihale/goke/releases?per_page=100&page=1>; rel="prev", '
            '<https://api.github.com/repos/xihale/goke/releases?per_page=100&page=3>; rel="next", '
            '<https://api.github.com/repos/xihale/goke/releases?per_page=100&page=5>; rel="last"'
        )
        self.assertEqual(
            gen.parse_next_link(header),
            "https://api.github.com/repos/xihale/goke/releases?per_page=100&page=3",
        )

    def test_returns_none_when_no_next_link(self) -> None:
        header = (
            '<https://api.github.com/repos/xihale/goke/releases?per_page=100&page=1>; rel="prev", '
            '<https://api.github.com/repos/xihale/goke/releases?per_page=100&page=1>; rel="first"'
        )
        self.assertIsNone(gen.parse_next_link(header))
        self.assertIsNone(gen.parse_next_link(None))
        self.assertIsNone(gen.parse_next_link(""))


class TestFetchGitHubReleasesPagination(unittest.TestCase):
    def test_merges_ios_releases_across_multiple_pages(self) -> None:
        page1_url = "https://api.github.com/repos/xihale/goke/releases?per_page=100"
        page2_url = "https://api.github.com/repos/xihale/goke/releases?per_page=100&page=2"
        page3_url = "https://api.github.com/repos/xihale/goke/releases?per_page=100&page=3"

        responses = {
            page1_url: _FakeHTTPResponse(
                [
                    _make_release("v0.0.1-beta.50"),
                    _make_release("ios-v0.0.1-beta.7", published_at="2026-12-18T11:14:37Z"),
                    _make_release("ios-v0.0.1-beta.9", draft=True),
                ],
                link=f'<{page2_url}>; rel="next", <{page3_url}>; rel="last"',
            ),
            page2_url: _FakeHTTPResponse(
                [
                    _make_release("ios-v0.0.1-beta.6", published_at="2026-12-14T12:14:11Z"),
                    _make_release("ios-v0.0.1-beta.5", ipa_name=""),
                ],
                link=f'<{page1_url}>; rel="prev", <{page3_url}>; rel="next"',
            ),
            page3_url: _FakeHTTPResponse(
                [
                    _make_release("ios-v0.0.1-beta.2", published_at="2026-11-29T15:49:03Z"),
                ],
                link=f'<{page2_url}>; rel="prev", <{page1_url}>; rel="first"',
            ),
        }
        requested_urls: list[str] = []

        def fake_urlopen(req: Any, timeout: int = 20) -> _FakeHTTPResponse:
            requested_urls.append(req.full_url)
            return responses[req.full_url]

        with mock.patch("urllib.request.urlopen", side_effect=fake_urlopen):
            versions = gen.fetch_github_ios_releases("xihale/goke")

        self.assertEqual(requested_urls, [page1_url, page2_url, page3_url])
        self.assertEqual([v["buildVersion"] for v in versions], ["12070", "12060", "12020"])

    def test_raises_on_cyclic_link_header(self) -> None:
        page1_url = "https://api.github.com/repos/xihale/goke/releases?per_page=100"
        page2_url = "https://api.github.com/repos/xihale/goke/releases?per_page=100&page=2"

        responses = {
            page1_url: _FakeHTTPResponse(
                [_make_release("ios-v0.0.1-beta.7")],
                link=f'<{page2_url}>; rel="next"',
            ),
            page2_url: _FakeHTTPResponse(
                [_make_release("ios-v0.0.1-beta.6")],
                link=f'<{page1_url}>; rel="next"',
            ),
        }

        def fake_urlopen(req: Any, timeout: int = 20) -> _FakeHTTPResponse:
            return responses[req.full_url]

        with (
            mock.patch("urllib.request.urlopen", side_effect=fake_urlopen),
            self.assertRaisesRegex(RuntimeError, "循环"),
        ):
            gen.fetch_github_ios_releases("xihale/goke")

    def test_raises_when_exceeding_max_pages(self) -> None:
        call_count = 0

        def fake_urlopen(req: Any, timeout: int = 20) -> _FakeHTTPResponse:
            nonlocal call_count
            call_count += 1
            next_page = call_count + 1
            return _FakeHTTPResponse(
                [_make_release(f"ios-v0.0.1-beta.{call_count}")],
                link=(
                    f"<https://api.github.com/repos/xihale/goke/releases"
                    f'?per_page=100&page={next_page}>; rel="next"'
                ),
            )

        with (
            mock.patch("urllib.request.urlopen", side_effect=fake_urlopen),
            self.assertRaisesRegex(RuntimeError, "最大页数"),
        ):
            gen.fetch_github_ios_releases("xihale/goke", max_pages=3)

        self.assertEqual(call_count, 3)


class TestValidateAltStoreManifest(unittest.TestCase):
    def test_repo_altstore_json_is_valid(self) -> None:
        altstore_path = REPO_ROOT / "altstore.json"
        self.assertEqual(validator.main([str(altstore_path)]), 0)

    def test_valid_manifest_passes(self) -> None:
        manifest = _make_valid_manifest()
        self.assertEqual(validator.validate_manifest(manifest), manifest)

    def test_invalid_manifests_fail_validation(self) -> None:
        cases: list[tuple[str, Any]] = [
            ("root not dict", []),
            ("missing root.name", {**_make_valid_manifest(), "name": ""}),
            (
                "wrong root.identifier",
                {**_make_valid_manifest(), "identifier": "com.example.other"},
            ),
            ("empty apps", {**_make_valid_manifest(), "apps": []}),
        ]

        def mutate_app(**overrides: Any) -> dict[str, Any]:
            m = copy.deepcopy(_make_valid_manifest())
            m["apps"][0].update(overrides)
            return m

        def mutate_version(**overrides: Any) -> dict[str, Any]:
            m = copy.deepcopy(_make_valid_manifest())
            m["apps"][0]["versions"][0].update(overrides)
            return m

        cases.extend(
            [
                ("missing apps[0].name", mutate_app(name="  ")),
                ("wrong bundleIdentifier", mutate_app(bundleIdentifier="com.wrong.id")),
                ("empty versions", mutate_app(versions=[])),
                ("missing version", mutate_version(version="")),
                ("non-numeric buildVersion", mutate_version(buildVersion="12080a")),
                ("unicode digit buildVersion", mutate_version(buildVersion="12²")),
                ("missing date", mutate_version(date="")),
                (
                    "http downloadURL",
                    mutate_version(downloadURL="http://example.com/app.goke.ios.ipa"),
                ),
                ("zero size", mutate_version(size=0)),
                ("negative size", mutate_version(size=-10)),
                ("bool size", mutate_version(size=True)),
                ("missing minOSVersion", mutate_version(minOSVersion="")),
            ]
        )

        for label, payload in cases:
            with self.subTest(case=label), self.assertRaises(ValueError):
                validator.validate_manifest(payload)

    def test_cli_returns_nonzero_on_invalid_file(self) -> None:
        with tempfile.TemporaryDirectory() as tmpdir:
            bad_path = Path(tmpdir) / "bad.json"
            bad_manifest = _make_valid_manifest()
            bad_manifest["apps"][0]["versions"][0]["downloadURL"] = "http://insecure.test/a.ipa"
            bad_path.write_text(json.dumps(bad_manifest), encoding="utf-8")

            self.assertEqual(validator.main([str(bad_path)]), 1)


class TestGeneratorValidatesBeforeWrite(unittest.TestCase):
    def test_refuses_to_write_invalid_manifest(self) -> None:
        with tempfile.TemporaryDirectory() as tmpdir:
            output_path = Path(tmpdir) / "altstore.json"
            exit_code = gen.main(
                [
                    "--add-release",
                    "--tag",
                    "ios-v0.0.1-beta.8",
                    "--ipa-url",
                    "http://insecure.example.com/app.goke.ios.ipa",
                    "--ipa-size",
                    "1024",
                    "--output",
                    str(output_path),
                ]
            )
            self.assertEqual(exit_code, 1)
            self.assertFalse(output_path.exists())

    def test_writes_valid_manifest(self) -> None:
        with tempfile.TemporaryDirectory() as tmpdir:
            output_path = Path(tmpdir) / "altstore.json"
            exit_code = gen.main(
                [
                    "--add-release",
                    "--tag",
                    "ios-v0.0.1-beta.8",
                    "--ipa-url",
                    "https://github.com/xihale/goke-ios/releases/download/ios-v0.0.1-beta.8/app.goke.ios.ipa",
                    "--ipa-size",
                    "7111388",
                    "--output",
                    str(output_path),
                ]
            )
            self.assertEqual(exit_code, 0)
            self.assertTrue(output_path.is_file())
            self.assertEqual(validator.main([str(output_path)]), 0)


if __name__ == "__main__":
    unittest.main()
