#!/usr/bin/env python3
"""Build the site into OUT_DIR (default: _site). It uses fake data only.

Usage: python3 site/build-demo.py [OUT_DIR]
It copies the home page, and writes the demo report to demo/index.html.
The fake data ends yesterday (UTC), so the report always opens on a week with data.
The GitHub Pages workflow runs this script. It reads no real Screen Time data.
"""
import importlib.util
import random
import re
import shutil
import sys
from datetime import datetime, timedelta, timezone
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
OUT = Path(sys.argv[1] if len(sys.argv) > 1 else ROOT / "_site")

spec = importlib.util.spec_from_file_location("screentime", ROOT / "python/screen-time-report.py")
mod = importlib.util.module_from_spec(spec)
sys.modules["screentime"] = mod  # dataclasses need the module in sys.modules
spec.loader.exec_module(mod)

rng = random.Random(7)
MAC, PHONE = ("mac", "MacBook Pro"), ("phone", "iPhone")
WORK = [  # (bundle id, weight)
    ("com.microsoft.VSCode", 5), ("com.google.Chrome", 4),
    ("com.tinyspeck.slackmacgap", 3), ("notion.id", 2), ("com.apple.Terminal", 2),
]
HOME = [
    ("com.burbn.instagram", 4), ("com.google.ios.youtube", 4), ("com.apple.MobileSMS", 2),
    ("com.spotify.client", 2), ("jp.naver.line", 3), ("com.apple.Safari", 2),
]
NAMES = {
    "com.microsoft.VSCode": "VS Code", "com.google.Chrome": "Chrome",
    "com.tinyspeck.slackmacgap": "Slack", "notion.id": "Notion",
    "com.apple.Terminal": "Terminal", "com.burbn.instagram": "Instagram",
    "com.google.ios.youtube": "YouTube", "com.apple.MobileSMS": "Messages",
    "com.spotify.client": "Spotify", "jp.naver.line": "LINE", "com.apple.Safari": "Safari",
}
CATS = {"com.tinyspeck.slackmacgap": "Social"}
DAYS = 35
TODAY = datetime.now(timezone.utc).replace(hour=0, minute=0, second=0, microsecond=0)
FIRST_DAY = TODAY - timedelta(days=DAYS)  # the last day is yesterday

sessions = []


def add(device, app, day_start, start_hour, minutes):
    start = day_start + start_hour * 3600
    sessions.append(mod.Session(app, start, start + minutes * 60, 0, device[0], device[1], start))


for d in range(DAYS):
    date = FIRST_DAY + timedelta(days=d)
    day = date.timestamp()
    weekend = date.weekday() >= 5
    # Mac: work blocks on weekdays, a little on weekends.
    hour = 9.0 + rng.random() * 1.5 if not weekend else 13 + rng.random() * 3
    end_hour = 18.5 + rng.random() * 1.5 if not weekend else hour + 2 + rng.random() * 2
    while hour < end_hour:
        if not weekend and 12 <= hour < 13:
            hour = 13
            continue
        app = rng.choices([w[0] for w in WORK], [w[1] for w in WORK])[0]
        minutes = rng.randint(8, 55)
        add(MAC, app, day, hour, minutes)
        hour += minutes / 60 + rng.random() * 0.12
    # iPhone: short bursts in the morning, at lunch and in the evening. More on weekends.
    slots = [(7.5, 9), (12, 13.3), (18.5, 23.5)] if not weekend else [(9, 12), (13, 17), (19, 23.7)]
    for low, high in slots:
        hour = low + rng.random()
        while hour < high:
            app = rng.choices([h[0] for h in HOME], [h[1] for h in HOME])[0]
            minutes = rng.randint(2, 28 if weekend else 18)
            add(PHONE, app, day, hour, minutes)
            hour += minutes / 60 + rng.random() * 0.4

defaults = mod.load_json_map(mod.DEFAULT_CATEGORIES, "default category")
payload = mod.build_payload(sessions, {**defaults, **CATS}, NAMES, {})

(OUT / "demo").mkdir(parents=True, exist_ok=True)
report = mod.render_report(payload)
# The site is light only. Remove the dark theme rule so the embedded demo matches.
report, removed = re.subn(r"@media\(prefers-color-scheme:dark\)\{:root\{[^}]*\}\}\n", "", report, count=1)
assert removed == 1, "dark theme rule not found in shared/report.html"
# The demo is static. Never use the app mode, even on a local http server.
live = 'const LIVE=location.protocol=="http:";'
assert report.count(live) == 1, "LIVE line not found in shared/report.html"
report = report.replace(live, "const LIVE=false;")
# The demo is read only. Hide the "Edit names" and "Download CSV" buttons and the dialog.
assert report.count("</head>") == 1, "</head> not found in shared/report.html"
report = report.replace("</head>", "<style>#edit,#ed,#csv{display:none!important}</style></head>")
# Ignore saved edits, so the demo always shows the original fake names.
saved = "JSON.parse(localStorage.getItem(k))"
assert report.count(saved) == 1, "saved edits line not found in shared/report.html"
report = report.replace(saved, "null")
# Open on the last 7 days with data. The default is the calendar week of today, which can be empty.
last_day = (TODAY - timedelta(days=1)).strftime("%Y-%m-%d")
start = '<script>\nlet D='
assert report.count(start) == 1, "script start not found in shared/report.html"
report = report.replace(start, '<script>\ntry{if(!sessionStorage.getItem("screentime-view"))'
                        f'sessionStorage.setItem("screentime-view",\'{{"end":"{last_day}"}}\')}}catch(e){{}}\nlet D=')
(OUT / "demo" / "index.html").write_text(report, encoding="utf-8")
shutil.copy(ROOT / "site" / "index.html", OUT / "index.html")
print(f"wrote {OUT} ({len(sessions)} fake sessions)")
