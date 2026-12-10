# Hours Gone: Screen Time Report

See how much time you spend in each app on your Mac and iPhone.
The app reads the Screen Time data that Apple already stores on your Mac. It records nothing in the background.
Everything runs on your computer. By default, the tools make no requests to the internet.
The app has one optional request: the update check (see below). It is off by default.

Not affiliated with Apple. Apple, macOS, and iPhone are trademarks of Apple Inc.

Provided "as is", without warranty of any kind. Use at your own risk. See the [MIT License](LICENSE).

## Views

The screenshots use fake data.
The [project site](https://ripsang.github.io/hours-gone-screen-time/) has a live [demo](https://ripsang.github.io/hours-gone-screen-time/demo/), also with fake data.

| Bars | Trend |
|---|---|
| ![Bars view](site/screenshots/bars.png) | ![Trend view](site/screenshots/trend.png) |
| **Heatmap** | **Timeline** |
| ![Heatmap view](site/screenshots/heatmap.png) | ![Timeline view](site/screenshots/timeline.png) |

## Install the app

Requirements: macOS 13 or later, Apple Silicon or Intel.
Tested only on macOS 26 with Apple Silicon. Other versions should work, but nobody has checked.
For iPhone data: the same Apple ID, and Screen Time "Share Across Devices" turned on.

1. Download `Hours-Gone-Screen-Time-Report.dmg` from the Releases page. Drag the app to `Applications`.
2. The app is not notarized. macOS blocks it the first time you open it.
   Open System Settings → Privacy & Security, then click `Open Anyway`.
   On macOS 14 and earlier, you can right-click the app and choose `Open` instead.
3. Turn on Full Disk Access for the app: System Settings → Privacy & Security → Full Disk Access.
   The app cannot read the Screen Time data without it.
4. Open the app. The dashboard opens in the app window. The `Refresh` button reads the data again.

### Update check (optional)

Click `Check for Updates…` in the app menu to check once. The app sends a request only when you click.
To check at each launch, turn on `Check for Updates on Launch`. It is off by default.
When it is on, the app sends one request to the GitHub releases API each time it opens.
The request has no Screen Time data. If a new version exists, an alert shows a link to the download page.
The app never downloads or installs an update by itself.

The app keeps the map files (see below) in `~/Library/Application Support/ScreenTimeReport/`.
Closing the window quits the app. The export buttons ask where to save the file.

## Python script (advanced)

The script writes a CSV with one row per session, and the same HTML report as a file.
It needs Python 3.9 or later, and no extra packages.
Turn on Full Disk Access for your terminal.

```
python3 python/screen-time-report.py --html
```

| Option | Effect |
|---|---|
| `--csv` | Write only the CSV. With no `--csv` and no `--html`, the script writes both. |
| `--out FILE` | CSV path. It also writes only the CSV. Default `python/output/screentime_<run date>_<first day>-<last day>.csv`. |
| `--sep CHAR` | CSV delimiter. Use `\t` for TSV. |
| `--since 7d` | Only newer data: `7d`, `24h`, `30m`, or a unix epoch. |
| `--html [PATH]` | Write only the HTML report. Default `python/output/screentime_<run date>_<first day>-<last day>.html`. |
| `--serve [PORT]` | Show the report in your browser and save edits to the map files. Default port 38417. Stop with Ctrl+C. |
| `--categories FILE` | Bundle id → category. Default `python/categories.json`. It overrides `shared/categories.default.json`. |
| `--app-names FILE` | Bundle id → display name. Default `python/app-names.json`. It overrides `shared/app-names.default.json`. |
| `--device-names FILE` | Device label → display name. Default `python/device-names.json`. |
| `--update-maps always\|never` | `always` (default) adds new apps and devices to the three map files with an empty value. |
| `--summary` | Print the top apps of each device. |

CSV columns: `device, device_id, app, start, end, seconds, tz_offset, recorded_at`.
`seconds` is the time in the foreground. `start` and `end` are unix times. `tz_offset` is the UTC offset in seconds.

## Data

Both tools read the Biome `App.InFocus` stream. It holds this Mac and all synced devices for about 30 days.
Each foreground period has a begin event and an end event, so durations are exact.
Background use is not recorded.
Data from an iPhone is as new as its last sync.

`com.apple.loginwindow` is the lock screen or login window. It can last many hours.
The report hides it by default.

## Map files

`app-names.json`, `categories.json`, and `device-names.json` are yours.
The tool creates them on the first run. Git ignores them, because they list your apps.
`shared/app-names.default.json` ships with the project too. It gives English names to common apps. Your `app-names.json` wins over it.
`shared/categories.default.json` ships with the project. It covers common apps, such as Apple apps, browsers, and chat apps. Your `categories.json` wins over it.
Each run adds new apps and devices with an empty value `""`. Fill them in later.
A value that is not empty is never changed by the tool.
An empty value counts as not set: the report shows the bundle id, or the category `Other`.

## HTML report

One file, no network access.

- Views: bars, trend line, heatmap, timeline.
- Heatmap modes: `Average` (by weekday and hour, per day), `Sum` (the same grid, as a total) and `Daily` (one row per date).
- Every view keeps the range you chose (`Day`, `Week`, or `All`). Use the arrows to move.
  The heatmap has no `Day`, and the timeline has no `All`. If you open one of them on that range, it switches to `Week`.
- Click a bar or a heatmap cell to rank the apps of that slot.
- Search accepts several terms separated by commas, such as `instagram, facebook`. It matches loosely.
- The system checkbox shows or hides items such as the lock screen.
- The Download CSV button saves the rows you see (hourly totals, with the current filters). It is not the same as the script CSV, which has one row per session.
  The file name has the same format as the script CSV: `screentime_<download date>_<first day>-<last day>.csv`.
- The Download Thumbnail button saves a 1080×1920 PNG, the size of an Instagram Story. Send it to your iPhone, for example with AirDrop.
  The picture follows the open view (bars, trend, heatmap, or timeline) and your settings: range, filters, group by, and heatmap mode.
  It shows categories and devices, never app names. When you group by app, it shows categories instead.
  A legend lists the biggest groups: 12 on bars, 8 on trend and timeline.
  The timeline and the daily heatmap show the newest 14 days.
  The file name is `hours-gone_<view>_<download date>.png`. The tool makes no request to the internet.
  Hover over the button to see a small preview of the picture.
- The Copy for AI button copies a text summary of the data you see (all days, current filters) to the clipboard.
  Paste it into an AI chat, such as ChatGPT or Claude, to get an analysis of your habits. The summary has totals, not raw sessions, and is about 8,000 characters.
  It contains your app names. The tool itself still makes no requests to the internet.

### Edit names

Click the edit button. Pick the `App`, `Device`, or `Category` tab, and type a value for each item.
Leave a field empty to use the original name.

- **In the app, or with `--serve`:** each edit is saved to `app-names.json`, `device-names.json`, or `categories.json`.
  The page loads again when you close the window.
- **In an HTML file from `--html`:** the browser keeps your edits, and they stay in that browser.
  Click `Export` to save the file, then put it in `python/`. The next run uses it.

## Build from source

```
app/packaging/build.sh    # builds app/dist/Hours-Gone-Screen-Time-Report.dmg, needs the Xcode command line tools
cd app && swift test      # tests of the Swift code
```

```
app/         Swift app, with packaging/ (scripts for the .app and the .dmg) and dist/ (the output)
python/      Python script
shared/      HTML report and default categories, used by both
```

## License

[MIT](LICENSE)

## Credits

Inspired by `screentime2csv` by FelixKohlhas.
