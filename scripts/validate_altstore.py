#!/usr/bin/env python3
"""Validate (and optionally format) an AltStore / SideStore Source v2 manifest.

Stdlib-only validator used by scripts/generate_altstore_source.py, CI workflows,
and local checks to guarantee altstore.json is valid JSON matching the expected
Goke schema.
"""

from __future__ import annotations

import argparse
import json
import sys
from pathlib import Path
from typing import Any

EXPECTED_BUNDLE_ID = "app.goke.ios"
EXPECTED_SOURCE_ID = "app.goke.source"


def _require_non_empty_str(obj: dict[str, Any], key: str, ctx: str) -> str:
    val = obj.get(key)
    if not isinstance(val, str) or not val.strip():
        raise ValueError(f"{ctx}.{key} must be a non-empty string")
    return val


def validate_manifest(data: Any) -> dict[str, Any]:
    if not isinstance(data, dict):
        raise ValueError("Manifest root must be a JSON object")

    _require_non_empty_str(data, "name", "root")
    identifier = _require_non_empty_str(data, "identifier", "root")
    if identifier != EXPECTED_SOURCE_ID:
        raise ValueError(f"root.identifier must be {EXPECTED_SOURCE_ID!r}, got {identifier!r}")

    apps = data.get("apps")
    if not isinstance(apps, list) or not apps:
        raise ValueError("root.apps must be a non-empty array")

    primary_app = apps[0]
    if not isinstance(primary_app, dict):
        raise ValueError("root.apps[0] must be an object")

    _require_non_empty_str(primary_app, "name", "apps[0]")
    bundle_id = _require_non_empty_str(primary_app, "bundleIdentifier", "apps[0]")
    if bundle_id != EXPECTED_BUNDLE_ID:
        raise ValueError(
            f"apps[0].bundleIdentifier must be {EXPECTED_BUNDLE_ID!r}, got {bundle_id!r}"
        )

    versions = primary_app.get("versions")
    if not isinstance(versions, list) or not versions:
        raise ValueError("apps[0].versions must be a non-empty array")

    for idx, entry in enumerate(versions):
        ctx = f"apps[0].versions[{idx}]"
        if not isinstance(entry, dict):
            raise ValueError(f"{ctx} must be an object")
        _require_non_empty_str(entry, "version", ctx)
        build_ver = _require_non_empty_str(entry, "buildVersion", ctx)
        if not (build_ver.isascii() and build_ver.isdigit()):
            raise ValueError(f"{ctx}.buildVersion must be numeric, got {build_ver!r}")
        _require_non_empty_str(entry, "date", ctx)
        download_url = _require_non_empty_str(entry, "downloadURL", ctx)
        if not download_url.startswith("https://"):
            raise ValueError(f"{ctx}.downloadURL must start with https://, got {download_url!r}")
        size = entry.get("size")
        if not isinstance(size, int) or isinstance(size, bool) or size <= 0:
            raise ValueError(f"{ctx}.size must be a positive integer, got {size!r}")
        _require_non_empty_str(entry, "minOSVersion", ctx)

    return data


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description="Validate AltStore / SideStore Source v2 JSON.")
    parser.add_argument("input", type=Path, help="Path to altstore.json to validate")
    parser.add_argument(
        "--output",
        type=Path,
        default=None,
        help="Optional destination path to write canonically formatted JSON",
    )
    args = parser.parse_args(argv if argv is not None else sys.argv[1:])

    try:
        raw = args.input.read_text(encoding="utf-8")
        data = json.loads(raw)
        validated = validate_manifest(data)
    except (OSError, json.JSONDecodeError, ValueError) as exc:
        print(f"AltStore manifest validation failed: {exc}", file=sys.stderr)
        return 1

    if args.output is not None:
        formatted = json.dumps(validated, ensure_ascii=False, indent=2) + "\n"
        args.output.parent.mkdir(parents=True, exist_ok=True)
        args.output.write_text(formatted, encoding="utf-8")

    latest = validated["apps"][0]["versions"][0]
    print(
        f"Valid AltStore manifest: {len(validated['apps'][0]['versions'])} versions, "
        f"latest={latest['version']} (build {latest['buildVersion']})."
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
