#!/usr/bin/env python3
"""Capture iOS Simulator/device screenshots via DebugBridgeServer and/or simctl.

Uses Python stdlib only. Requires a running Debug build of GokeApp so the
loopback `#if DEBUG` bridge (`127.0.0.1:18923`) is reachable.
"""

from __future__ import annotations

import argparse
import html
import json
import subprocess
import sys
import time
import urllib.error
import urllib.parse
import urllib.request
from pathlib import Path

PNG_MAGIC = b"\x89PNG\r\n\x1a\n"

DEFAULT_ROUTES: list[tuple[str, str]] = [
    ("timetable", "goke://timetable"),
    ("today", "goke://today"),
    ("calendar", "goke://calendar"),
    ("todo", "goke://todo"),
    ("countdowns", "goke://countdowns"),
    ("me", "goke://me"),
    ("preferences", "goke://preferences"),
]

VALID_THEMES = ("light", "dark", "system")

GALLERY_CSS = """\
:root {
  color-scheme: light dark;
  font-family: -apple-system, BlinkMacSystemFont, "SF Pro Text", "PingFang SC", sans-serif;
}
body {
  margin: 0;
  padding: 24px;
  background: Canvas;
  color: CanvasText;
}
h1 {
  margin: 0 0 8px;
  font-size: 20px;
}
.meta {
  margin: 0 0 20px;
  font-size: 13px;
  opacity: 0.72;
}
.grid {
  display: grid;
  grid-template-columns: repeat(auto-fill, minmax(260px, 1fr));
  gap: 20px;
}
figure {
  margin: 0;
  padding: 12px;
  border-radius: 14px;
  border: 1px solid color-mix(in srgb, CanvasText 12%, transparent);
  background: color-mix(in srgb, Canvas 96%, CanvasText 4%);
}
figcaption {
  margin-top: 10px;
  font-size: 13px;
  display: flex;
  justify-content: space-between;
  gap: 8px;
}
img {
  width: 100%;
  height: auto;
  display: block;
  border-radius: 8px;
  border: 1px solid color-mix(in srgb, CanvasText 10%, transparent);
}
"""


def parse_routes(raw: str | None) -> list[tuple[str, str]]:
    if not raw or not raw.strip():
        return list(DEFAULT_ROUTES)
    routes: list[tuple[str, str]] = []
    for item in raw.split(","):
        entry = item.strip()
        if not entry:
            continue
        if "=" not in entry:
            raise ValueError(f"Invalid route entry '{entry}'; expected name=goke://...")
        name, url = entry.split("=", 1)
        name = name.strip()
        url = url.strip()
        if not name or not url:
            raise ValueError(f"Invalid route entry '{entry}'; name and url must be non-empty")
        routes.append((name, url))
    if not routes:
        raise ValueError("Route list is empty")
    return routes


def parse_themes(raw: str) -> list[str]:
    themes = [t.strip().lower() for t in raw.split(",") if t.strip()]
    if not themes:
        raise ValueError("At least one theme is required")
    for theme in themes:
        if theme not in VALID_THEMES:
            raise ValueError(f"Unsupported theme '{theme}'; expected one of {VALID_THEMES}")
    return themes


def bridge_url(host: str, port: int, path: str, query: dict[str, str] | None = None) -> str:
    base = f"http://{host}:{port}{path}"
    if query:
        return f"{base}?{urllib.parse.urlencode(query)}"
    return base


def http_get(url: str, timeout: float = 15.0) -> tuple[int, bytes, dict[str, str]]:
    req = urllib.request.Request(url, method="GET")
    with urllib.request.urlopen(req, timeout=timeout) as resp:
        status = getattr(resp, "status", 200)
        headers = {k.lower(): v for k, v in resp.headers.items()}
        return status, resp.read(), headers


def wait_for_bridge(host: str, port: int, timeout_s: float) -> dict[str, object]:
    ping_url = bridge_url(host, port, "/ping")
    deadline = time.monotonic() + timeout_s
    last_error: str = "no response yet"
    while time.monotonic() < deadline:
        try:
            status, body, _ = http_get(ping_url, timeout=3.0)
            if status == 200:
                payload = json.loads(body.decode("utf-8"))
                if isinstance(payload, dict) and payload.get("ok") is True:
                    return payload
                last_error = f"unexpected payload: {payload}"
            else:
                last_error = f"HTTP {status}"
        except (urllib.error.URLError, TimeoutError, OSError, json.JSONDecodeError) as exc:
            last_error = str(exc)
        time.sleep(0.5)
    raise RuntimeError(
        f"DebugBridgeServer at {ping_url} did not become ready within {timeout_s:.1f}s ({last_error})"
    )


def call_json(host: str, port: int, path: str, query: dict[str, str]) -> dict[str, object]:
    url = bridge_url(host, port, path, query)
    status, body, _ = http_get(url, timeout=15.0)
    if status != 200:
        raise RuntimeError(f"GET {url} returned HTTP {status}: {body.decode('utf-8', 'replace')}")
    payload = json.loads(body.decode("utf-8"))
    if not isinstance(payload, dict):
        raise RuntimeError(f"GET {url} returned non-object JSON: {payload}")
    return payload


def capture_bridge(host: str, port: int, out_path: Path) -> dict[str, object]:
    url = bridge_url(host, port, "/screenshot")
    status, data, headers = http_get(url, timeout=20.0)
    if status != 200 or not data.startswith(PNG_MAGIC):
        raise RuntimeError(
            f"Bridge screenshot failed (HTTP {status}, {len(data)} bytes, "
            f"header={data[:8]!r})"
        )
    out_path.write_bytes(data)
    return {
        "file": out_path.name,
        "method": "bridge",
        "captureMethod": headers.get("x-capture-method", "unknown"),
        "bytes": len(data),
    }


def capture_simctl(udid: str, out_path: Path) -> dict[str, object]:
    cmd = ["xcrun", "simctl", "io", udid, "screenshot", "--type=png", str(out_path)]
    proc = subprocess.run(cmd, capture_output=True, text=True, check=False)
    if proc.returncode != 0:
        raise RuntimeError(
            f"simctl screenshot failed (rc={proc.returncode}): {proc.stderr.strip()}"
        )
    data = out_path.read_bytes()
    if not data.startswith(PNG_MAGIC):
        raise RuntimeError(f"simctl produced invalid PNG at {out_path} ({len(data)} bytes)")
    return {
        "file": out_path.name,
        "method": "simctl",
        "bytes": len(data),
    }


def write_gallery(out_dir: Path, entries: list[dict[str, object]], info: dict[str, object]) -> None:
    (out_dir / "manifest.json").write_text(
        json.dumps({"bridge": info, "screenshots": entries}, ensure_ascii=False, indent=2) + "\n",
        encoding="utf-8",
    )
    (out_dir / "styles.css").write_text(GALLERY_CSS, encoding="utf-8")

    cards: list[str] = []
    for entry in entries:
        filename = str(entry["file"])
        route_name = str(entry.get("route", filename))
        theme = str(entry.get("theme", ""))
        method = str(entry.get("method", ""))
        size_kb = int(entry.get("bytes", 0)) / 1024.0
        label = html.escape(f"{route_name} ({theme})")
        detail = html.escape(f"{method} · {size_kb:.1f} KB")
        escaped_file = html.escape(filename)
        cards.append(
            f'    <figure>\n'
            f'      <a href="{escaped_file}"><img src="{escaped_file}" alt="{label}"></a>\n'
            f'      <figcaption><strong>{label}</strong><span>{detail}</span></figcaption>\n'
            f'    </figure>'
        )

    meta = html.escape(
        f"{len(entries)} screenshots · generated by capture_ios_screenshots.py"
    )
    html_doc = (
        "<!doctype html>\n"
        '<html lang="zh-CN">\n'
        "<head>\n"
        '  <meta charset="utf-8">\n'
        '  <meta name="viewport" content="width=device-width, initial-scale=1">\n'
        '  <meta http-equiv="Content-Security-Policy" '
        "content=\"default-src 'none'; img-src 'self'; style-src 'self'\">\n"
        "  <title>Goke iOS Screenshots</title>\n"
        '  <link rel="stylesheet" href="styles.css">\n'
        "</head>\n"
        "<body>\n"
        "  <h1>Goke iOS 截图预览</h1>\n"
        f'  <p class="meta">{meta}</p>\n'
        '  <div class="grid">\n'
        + "\n".join(cards)
        + "\n  </div>\n"
        "</body>\n"
        "</html>\n"
    )
    (out_dir / "index.html").write_text(html_doc, encoding="utf-8")


def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(
        description="Capture Goke iOS screenshots via DebugBridgeServer and/or simctl."
    )
    parser.add_argument("--out-dir", default="screenshots", help="Output directory for PNG files.")
    parser.add_argument("--host", default="127.0.0.1", help="DebugBridgeServer host.")
    parser.add_argument("--port", type=int, default=18923, help="DebugBridgeServer port.")
    parser.add_argument(
        "--themes",
        default="light,dark",
        help="Comma-separated themes: light,dark,system (default: light,dark).",
    )
    parser.add_argument(
        "--routes",
        default="",
        help="Optional comma-separated overrides: name=goke://route,...",
    )
    parser.add_argument(
        "--wait",
        type=float,
        default=1.2,
        help="Seconds to wait after switching theme/route before capturing (default: 1.2).",
    )
    parser.add_argument(
        "--startup-timeout",
        type=float,
        default=30.0,
        help="Seconds to wait for DebugBridgeServer /ping (default: 30).",
    )
    parser.add_argument(
        "--method",
        choices=("bridge", "simctl", "both"),
        default="bridge",
        help="Capture method (default: bridge).",
    )
    parser.add_argument(
        "--udid",
        default="booted",
        help="iOS Simulator UDID for simctl capture (default: booted).",
    )
    parser.add_argument(
        "--no-gallery",
        action="store_true",
        help="Skip generating index.html and manifest.json.",
    )
    return parser


def main(argv: list[str] | None = None) -> int:
    args = build_parser().parse_args(argv)
    themes = parse_themes(args.themes)
    routes = parse_routes(args.routes)

    out_dir = Path(args.out_dir)
    out_dir.mkdir(parents=True, exist_ok=True)

    print(f"Waiting for DebugBridgeServer at http://{args.host}:{args.port}/ping ...")
    ping_info = wait_for_bridge(args.host, args.port, args.startup_timeout)
    print(f"Bridge ready: {json.dumps(ping_info, ensure_ascii=False)}")

    try:
        dismiss_resp = call_json(args.host, args.port, "/debug/dismiss-telemetry-notice", {})
        print(f"Dismissed telemetry notice: {json.dumps(dismiss_resp, ensure_ascii=False)}")
    except Exception as exc:  # noqa: BLE001
        print(f"WARN: could not dismiss telemetry notice: {exc}", file=sys.stderr)

    try:
        seed_resp = call_json(args.host, args.port, "/debug/seed-demo", {})
        print(f"Seeded demo data: {json.dumps(seed_resp, ensure_ascii=False)}")
    except Exception as exc:  # noqa: BLE001
        print(f"WARN: could not seed demo data: {exc}", file=sys.stderr)
    time.sleep(0.8)

    entries: list[dict[str, object]] = []
    failures: list[str] = []

    for theme in themes:
        resp = call_json(args.host, args.port, "/theme", {"mode": theme})
        if resp.get("ok") is not True:
            raise RuntimeError(f"Failed to switch theme to '{theme}': {resp}")
        print(f"Theme set to {theme}")

        for route_name, route_url in routes:
            resp = call_json(args.host, args.port, "/route", {"url": route_url})
            if resp.get("ok") is not True:
                msg = f"{theme}/{route_name}: route '{route_url}' rejected: {resp}"
                print(f"WARN: {msg}", file=sys.stderr)
                failures.append(msg)
                continue

            time.sleep(max(0.0, args.wait))
            stem = f"{theme}_{route_name}"

            if args.method in ("bridge", "both"):
                suffix = "_bridge" if args.method == "both" else ""
                path = out_dir / f"{stem}{suffix}.png"
                try:
                    entry = capture_bridge(args.host, args.port, path)
                    entry["route"] = route_name
                    entry["url"] = route_url
                    entry["theme"] = theme
                    entries.append(entry)
                    print(f"Captured {path.name} ({entry['bytes']} bytes, bridge)")
                except Exception as exc:  # noqa: BLE001
                    msg = f"{theme}/{route_name} (bridge): {exc}"
                    print(f"WARN: {msg}", file=sys.stderr)
                    failures.append(msg)

            if args.method in ("simctl", "both"):
                suffix = "_simctl" if args.method == "both" else ""
                path = out_dir / f"{stem}{suffix}.png"
                try:
                    entry = capture_simctl(args.udid, path)
                    entry["route"] = route_name
                    entry["url"] = route_url
                    entry["theme"] = theme
                    entries.append(entry)
                    print(f"Captured {path.name} ({entry['bytes']} bytes, simctl)")
                except Exception as exc:  # noqa: BLE001
                    msg = f"{theme}/{route_name} (simctl): {exc}"
                    print(f"WARN: {msg}", file=sys.stderr)
                    failures.append(msg)

    if not args.no_gallery and entries:
        write_gallery(out_dir, entries, ping_info)
        print(f"Wrote gallery: {out_dir / 'index.html'}")

    if not entries:
        print("ERROR: no screenshots were captured", file=sys.stderr)
        return 1
    if failures:
        print(f"Completed with {len(failures)} warning(s):", file=sys.stderr)
        for failure in failures:
            print(f"  - {failure}", file=sys.stderr)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
