#!/usr/bin/env python3
"""Export macOS and iPhone Screen Time usage to CSV and HTML reports.

The data source is the Biome App.InFocus stream. It needs Full Disk Access.
The stream holds SEGB files with protobuf records. Each record is a
foreground "begin" or "end" event for one bundle id. Biome keeps this Mac
and every synced device, such as an iPhone, for about 30 days.

Run ``python3 screen-time-report.py --help`` for the options.
"""

from __future__ import annotations

import argparse
import csv
import functools
import json
import re
import sqlite3
import struct
import subprocess
import sys
import time
import webbrowser
from collections import Counter, defaultdict
from contextlib import closing
from dataclasses import dataclass
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from typing import Dict, Iterable, Iterator, List, Optional, Tuple

HERE = Path(__file__).resolve().parent
SHARED = HERE.parent / "shared"  # files that the Swift app also uses
TEMPLATES = SHARED
OUTPUT_DIR = HERE / "output"
DEFAULT_CATEGORIES = SHARED / "categories.default.json"
DEFAULT_APP_NAMES = SHARED / "app-names.default.json"
BIOME_STREAM = Path("~/Library/Biome/streams/restricted/App.InFocus").expanduser()
BIOME_SYNC_DB = Path("~/Library/Biome/sync/sync.db").expanduser()

APPLE_EPOCH = 978307200  # seconds from 1970-01-01 to 2001-01-01
PLATFORM_NAMES = {1: "iPad", 2: "iPhone", 3: "Mac"}
UNKNOWN_CATEGORY = "Other"
CSV_FIELDS = [
    "device", "device_id", "app", "start", "end",
    "seconds", "tz_offset", "recorded_at",
]

Event = Tuple[float, str, bool]  # (unix time, bundle id, is_begin)


@dataclass(frozen=True)
class Session:
    """One continuous foreground period of one app on one device."""

    app: str
    start: float
    end: float
    tz: int
    device_id: str
    device: str
    created: float

    @property
    def usage(self) -> float:
        return self.end - self.start


# ---------- helpers ----------

def warn(message: str) -> None:
    print(f"warn: {message}", file=sys.stderr)


def open_readonly(path: Path) -> sqlite3.Connection:
    return sqlite3.connect(f"file:{path}?mode=ro", uri=True)


def local_tz_offset() -> int:
    """Seconds east of UTC."""
    return -(time.altzone if time.daylight else time.timezone)


@functools.lru_cache(maxsize=1)
def local_label() -> str:
    try:
        model = subprocess.run(
            ["sysctl", "-n", "hw.model"], capture_output=True, text=True, timeout=5,
        ).stdout.strip()
    except (OSError, subprocess.SubprocessError):
        model = ""
    return f"{model or 'Mac'} (this Mac)"


def parse_since(text: Optional[str], now: float) -> float:
    """Return a unix time from "7d", "24h", "30m", an epoch, or None (all time)."""
    if text is None:
        return 0.0
    match = re.fullmatch(r"(\d+)([dhm])", text.strip())
    if not match:
        return float(text)
    unit = {"d": 86400, "h": 3600, "m": 60}[match.group(2)]
    return now - int(match.group(1)) * unit


def load_json_map(path: Path, what: str) -> Dict[str, str]:
    """Read a map file. Entries with an empty value are not filled in yet, so they are skipped."""
    try:
        table = json.loads(path.read_text(encoding="utf-8"))
    except FileNotFoundError:
        warn(f"{what} file {path} not found, skipped")
        return {}
    return {key: value for key, value in table.items() if value}


def read_map(path: Path) -> Dict[str, str]:
    return json.loads(path.read_text(encoding="utf-8")) if path.exists() else {}


def write_map(path: Path, table: Dict[str, str]) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(json.dumps(table, ensure_ascii=False, indent=1, sort_keys=True),
                    encoding="utf-8")


def add_missing_keys(path: Path, seen: Iterable[str]) -> int:
    """Add each unknown key with an empty value. Existing entries never change."""
    table = read_map(path)
    missing = set(seen) - set(table)
    if missing:
        table.update(dict.fromkeys(missing, ""))
        write_map(path, table)
    return len(missing)


def set_map_value(path: Path, key: str, value: str) -> None:
    """Save one edit from the report. An empty value means "not set"."""
    table = read_map(path)
    table[key] = value
    write_map(path, table)


# ---------- source: Biome (this Mac and synced devices) ----------

# Record fields: 2 varint, 3 varint (1 = begin, 0 = end), 4 double, 6 string.
_EVENT_PATTERN = re.compile(
    rb"\x10[\x00-\x7f]\x18([\x00\x01])\x21(.{8})\x32([\x01-\x7f])", re.DOTALL
)
_BUNDLE_PATTERN = re.compile(r"[\w\-]+(\.[\w\-]+)+")
_APPLE_TIME_RANGE = (6.0e8, 1.0e9)  # years 2020 to 2032, drops false matches


def read_segb_events(path: Path) -> Iterator[Event]:
    try:
        data = path.read_bytes()
    except OSError:
        return
    if not data.startswith(b"SEGB"):
        return
    for match in _EVENT_PATTERN.finditer(data):
        (apple_time,) = struct.unpack("<d", match.group(2))
        name_end = match.end() + match.group(3)[0]
        try:
            bundle = data[match.end():name_end].decode("utf-8")
        except UnicodeDecodeError:
            continue
        if _APPLE_TIME_RANGE[0] < apple_time < _APPLE_TIME_RANGE[1] \
                and _BUNDLE_PATTERN.fullmatch(bundle):
            yield apple_time + APPLE_EPOCH, bundle, match.group(1) == b"\x01"


def pair_events(events: Iterable[Event]) -> Iterator[Tuple[str, float, float]]:
    """Turn begin/end events into (app, start, end). Unmatched events are dropped."""
    begun: Dict[str, float] = {}
    for when, app, is_begin in sorted(set(events)):
        if is_begin:
            begun[app] = when
        elif app in begun:
            yield app, begun.pop(app), when


def peer_labels() -> Dict[str, str]:
    """Map a Biome peer id to a device label such as "iPhone (24B156)"."""
    labels: Dict[str, str] = {}
    try:
        with closing(open_readonly(BIOME_SYNC_DB)) as con:
            for peer, platform, build in con.execute(
                "SELECT device_identifier, platform, model FROM DevicePeer"
            ):
                labels[peer] = f"{PLATFORM_NAMES.get(platform, 'Device')} ({build})"
    except sqlite3.Error as error:
        warn(f"cannot read Biome sync.db ({error})")
    return labels


def biome_sessions(since: float, now: float) -> List[Session]:
    if not BIOME_STREAM.is_dir():
        warn(f"{BIOME_STREAM} not found, skipped")
        return []
    labels = peer_labels()
    tz = local_tz_offset()
    folders = [(peer, labels.get(peer.name, peer.name)) for peer in
               sorted((BIOME_STREAM / "remote").glob("*")) if peer.is_dir()]
    folders.append((BIOME_STREAM / "local", local_label()))
    sessions = []
    for folder, device in folders:
        device_id = "" if folder.name == "local" else folder.name
        events = (event for file in sorted(folder.glob("*")) if file.is_file()
                  for event in read_segb_events(file))
        sessions.extend(
            Session(app, start, end, tz, device_id, device, now)
            for app, start, end in pair_events(events) if start >= since
        )
    return sessions


# ---------- outputs ----------

def write_csv(sessions: List[Session], path: Path, delimiter: str) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    with path.open("w", newline="", encoding="utf-8") as file:
        writer = csv.writer(file, delimiter=delimiter)
        writer.writerow(CSV_FIELDS)
        for s in sessions:
            writer.writerow([
                s.device, s.device_id, s.app, round(s.start), round(s.end),
                round(s.usage), s.tz, f"{s.created:.6f}",
            ])


def print_summary(sessions: List[Session]) -> None:
    per_device: Dict[str, Counter] = defaultdict(Counter)
    for s in sessions:
        per_device[s.device][s.app] += s.usage
    for device, apps in per_device.items():
        count = sum(1 for s in sessions if s.device == device)
        print(f"\n[{device}] {count} sessions, {sum(apps.values()) / 3600:.1f}h",
              file=sys.stderr)
        for app, seconds in apps.most_common(10):
            print(f"  {seconds / 60:6.0f}m  {app}", file=sys.stderr)


def split_by_hour(start: float, end: float, tz: int) -> Iterator[Tuple[str, int, float]]:
    """Yield (local day, local hour, seconds) pieces of one session."""
    cursor = start
    while cursor < end:
        local = cursor + tz
        next_hour = local - local % 3600 + 3600 - tz
        piece_end = min(end, next_hour)
        moment = time.gmtime(local)
        yield time.strftime("%Y-%m-%d", moment), moment.tm_hour, piece_end - cursor
        cursor = piece_end


def split_by_day(start: float, end: float, tz: int) -> Iterator[Tuple[str, int, int]]:
    """Yield (local day, first second, last second) pieces of one session. Seconds count from local midnight."""
    cursor = start
    while cursor < end:
        local = cursor + tz
        midnight = local - local % 86400
        piece_end = min(end, midnight + 86400 - tz)
        yield (time.strftime("%Y-%m-%d", time.gmtime(local)),
               int(local - midnight), int(piece_end + tz - midnight))
        cursor = piece_end


def build_payload(
    sessions: List[Session],
    categories: Dict[str, str],
    names: Dict[str, str],
    device_names: Dict[str, str],
) -> dict:
    """Aggregate sessions into hour buckets, the data format of the HTML templates."""
    devices: Dict[str, int] = {}
    apps: Dict[str, int] = {}
    buckets: Dict[Tuple[int, str, int, int], float] = defaultdict(float)
    spans: List[list] = []
    for s in sessions:
        device = devices.setdefault(s.device, len(devices))
        app = apps.setdefault(s.app, len(apps))
        for day, hour, seconds in split_by_hour(s.start, s.end, s.tz):
            buckets[(device, day, hour, app)] += seconds
        for day, first, last in split_by_day(s.start, s.end, s.tz):
            if last > first:
                spans.append([device, day, first, last, app])
    app_ids = list(apps)
    category_of = [categories.get(app, UNKNOWN_CATEGORY) for app in app_ids]
    cats = sorted(set(category_of))
    unseen = [
        ("app", names, apps), ("cat", categories, apps), ("dev", device_names, devices),
    ]
    return {
        # Map entries without data now. The HTML export keeps them.
        "extra": {tab: {k: v for k, v in table.items() if k not in seen}
                  for tab, table, seen in unseen},
        "deviceKeys": list(devices),
        "devices": [device_names.get(d, d) for d in devices],
        "apps": app_ids,
        "names": [names.get(app, app) for app in app_ids],
        "cats": cats,
        "appCat": [cats.index(c) for c in category_of],
        "rows": [[d, day, h, a, int(sec)] for (d, day, h, a), sec in sorted(buckets.items())],
        "sessions": sorted(spans),
    }


def default_path(prefix: str, ext: str, sessions: List[Session], now: float) -> Path:
    """Default name: <prefix>_<run date>_<first day>-<last day>.<ext>."""
    def fmt(pattern: str, stamp: float) -> str:
        return time.strftime(pattern, time.localtime(stamp))

    name = f"{prefix}_{fmt('%Y%m%d', now)}"
    if sessions:
        name += f"_{fmt('%m%d', sessions[0].start)}-{fmt('%m%d', max(s.end for s in sessions))}"
    return OUTPUT_DIR / f"{name}.{ext}"


def render_report(payload: dict) -> str:
    html = (TEMPLATES / "report.html").read_text(encoding="utf-8")
    data = json.dumps(payload, separators=(",", ":")).replace("</", "<\\/")
    return html.replace("__DATA__", data)


def write_report(path: Path, payload: dict) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(render_report(payload), encoding="utf-8")
    print(f"wrote HTML report to {path}", file=sys.stderr)


def collect(args: argparse.Namespace, now: float) -> List[Session]:
    """Read the sessions, and add the new apps and devices to the map files."""
    sessions = sorted(biome_sessions(parse_since(args.since, now), now), key=lambda s: s.start)
    if args.update_maps == "always":
        defaults = load_json_map(DEFAULT_CATEGORIES, "default category")
        default_names = load_json_map(DEFAULT_APP_NAMES, "default app name")
        seen = {
            args.app_names: {s.app for s in sessions} - default_names.keys(),
            args.categories: {s.app for s in sessions} - defaults.keys(),
            args.device_names: {s.device for s in sessions},
        }
        for path, keys in seen.items():
            added = add_missing_keys(path, keys)
            if added:
                print(f"added {added} new keys to {path.name}. Fill in the empty values",
                      file=sys.stderr)
    return sessions


def make_payload(sessions: List[Session], args: argparse.Namespace) -> dict:
    return build_payload(
        [s for s in sessions if s.end > s.start],
        {**load_json_map(DEFAULT_CATEGORIES, "default category"),
         **load_json_map(args.categories, "category")},
        {**load_json_map(DEFAULT_APP_NAMES, "default app name"),
         **load_json_map(args.app_names, "app name")},
        load_json_map(args.device_names, "device name"),
    )


def serve(args: argparse.Namespace, port: int) -> None:
    """Show the report in the browser. Edits in the page are saved to the map files."""
    files = {"app": args.app_names, "cat": args.categories, "dev": args.device_names}
    host = f"127.0.0.1:{port}"

    class Handler(BaseHTTPRequestHandler):
        def reply(self, status: int, body: bytes = b"", kind: str = "text/plain") -> None:
            self.send_response(status)
            self.send_header("Content-Type", kind)
            self.send_header("Content-Length", str(len(body)))
            self.send_header("Cache-Control", "no-store")
            self.end_headers()
            self.wfile.write(body)

        def do_GET(self) -> None:
            # A page of another site can reach this server by DNS rebinding. Its Host differs.
            if self.headers.get("Host") != host:
                return self.reply(403, b"forbidden")
            if self.path.split("?")[0] != "/":
                return self.reply(404, b"not found")
            html = render_report(make_payload(collect(args, time.time()), args))
            return self.reply(200, html.encode(), "text/html; charset=utf-8")

        def do_POST(self) -> None:
            # Only the report page may save. A page of another site cannot pass these checks.
            origin = self.headers.get("Origin", f"http://{host}")
            if not (self.path == "/map" and self.headers.get("Host") == host
                    and origin == f"http://{host}"
                    and self.headers.get("Content-Type", "").startswith("application/json")):
                return self.reply(403, b"forbidden")
            try:
                edit = json.loads(self.rfile.read(int(self.headers.get("Content-Length", 0))))
                set_map_value(files[edit["tab"]], str(edit["key"]), str(edit["value"]))
            except (KeyError, ValueError, TypeError):
                return self.reply(400, b"bad request")
            return self.reply(204)

        def log_message(self, *_args) -> None:
            pass

    try:
        server = ThreadingHTTPServer(("127.0.0.1", port), Handler)
    except OSError as error:
        sys.exit(f"cannot listen on port {port}: {error}. Try --serve PORT")
    print(f"serving http://{host}/  (Ctrl+C to stop)", file=sys.stderr)
    webbrowser.open(f"http://{host}/")
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        pass


# ---------- command line ----------

def parse_args(argv: Optional[List[str]] = None) -> argparse.Namespace:
    parser = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    parser.add_argument("--out", type=Path, default=None, metavar="FILE",
                        help="CSV path (default: output/screentime_<date>_<first>-<last>.csv)")
    parser.add_argument("--sep", default=",", help="CSV delimiter, \\t for tab")
    parser.add_argument("--since", help="only newer data: 7d, 24h, 30m or a unix epoch")
    parser.add_argument("--csv", action="store_true",
                        help="write only the CSV (no --csv or --html: write both)")
    parser.add_argument("--html", nargs="?", const=True, type=Path,
                        metavar="PATH", help="write only the HTML report (default: "
                        "output/screentime_<date>_<first>-<last>.html)")
    parser.add_argument("--serve", nargs="?", const=38417, type=int, metavar="PORT",
                        help="show the report in the browser; edits are saved to the map files")
    parser.add_argument("--categories", type=Path, default=HERE / "categories.json",
                        metavar="FILE",
                        help="JSON map: bundle id -> category (overrides the defaults)")
    parser.add_argument("--app-names", type=Path, default=HERE / "app-names.json",
                        metavar="FILE", help="JSON map: bundle id -> display name")
    parser.add_argument("--device-names", type=Path, default=HERE / "device-names.json",
                        metavar="FILE", help="JSON map: device model -> display name")
    parser.add_argument("--update-maps", choices=("always", "never"), default="always",
                        help="always: add new apps and devices to the map files with an "
                             "empty value to fill in (default)")
    parser.add_argument("--summary", action="store_true", help="print top apps per device")
    return parser.parse_args(argv)


def main(argv: Optional[List[str]] = None) -> None:
    args = parse_args(argv)
    if args.serve:
        return serve(args, args.serve)
    now = time.time()
    sessions = collect(args, now)
    both = not (args.csv or args.html or args.out)
    if both or args.csv or args.out:
        csv_path = args.out or default_path("screentime", "csv", sessions, now)
        write_csv(sessions, csv_path, args.sep.replace("\\t", "\t"))
        print(f"wrote {len(sessions)} rows to {csv_path}", file=sys.stderr)
    if both or args.html:
        path = args.html if isinstance(args.html, Path) else default_path("screentime", "html", sessions, now)
        write_report(path, make_payload(sessions, args))
    if args.summary:
        print_summary(sessions)


if __name__ == "__main__":
    main()
