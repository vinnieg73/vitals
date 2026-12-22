# Vitals

A Mac menu bar app that shows what Activity Monitor shows, with every stat up front instead of behind tabs. Three
dials in the menu bar, a drop-down with six small charts and the top memory users, and a full window with the same
charts over 5 minutes, 1 hour or 12 hours plus every process. Help (⌘?) explains every number in plain English.

Where things stand now: `HANDOFF.md`. The feed the Swift side sends the pages: `DATA.md`. Lessons learned the hard
way: `CLAUDE.md`. Every change before 2026-11-10: `docs/HISTORY.md`.

## What it shows

### Menu bar
- **A picture only**: never a number or other changing text, and always the same width (every state is one
  58 x 22 pt picture, a 64 pt item), so the menu bar never re-lays out.
- **Three dials, CPU, GPU and RAM**, each needle at how busy that part is (RAM = memory used %).
- **A strained dial and its name turn amber, red when critical.** RAM: memory pressure (70% / 85%), macOS's own
  memory level, or swap judged by size (45% of RAM and at least 4 GB / 75% of RAM). CPU or GPU: 85%+ for 30 s,
  never red. The verdict is made once per sample (`StatusIcon.Judge`, in the sampler) and sent to the pages as
  `strain`, so the icon, the drop-down and the window always agree. Every line is lower on the way out than on the
  way in, so nothing flickers.
- **Heat or low disk space take over from the dials**: a thermometer or a drive, itself amber or red (no dot or
  badge), with two short fixed words beside it: "MAC HOT", "DISK LOW", "DISK FULL" when critical. (Vinnie's pick,
  2026-12-14: the bare drive got mistaken for a RAM logo.) Disk: under 10% free (out at 12%), red under 3% (out at
  4%). Heat: macOS's thermal state serious / critical. The dials come back when the cause is gone.
- **No battery**: the system's own icon shows it.
- Preview: `Resources/menubar-states-{light,dark}.png` (the pictures Help shows; Help cuts each state out of them by
  position, so a redraw with other states needs `.mb` in help.html and scripts/test-help.js updated). Redraw with
  `Vitals --render menubar <out.png> [light|dark]`.

### Drop-down (click the menu bar item)
Six rows, top to bottom in the order the dials read left to right: **CPU, GPU, Memory** (the RAM dial), then
**Disk, Network, Energy** (Vinnie, 2026-12-15; Memory used to be first). The page finds each row by its id, never by
its place. Each row is a 5-minute chart and a column of numbers:

| Row | Shows |
|---|---|
| CPU | total %; "User 22.4 · Sys 11.1" (no decimals once either is at 100) |
| GPU | % busy; the GPU's memory in use; its core count (the window adds Pixels and Shapes, how busy its drawing and geometry halves are) |
| Memory | % used; RAM used / total; swap used / total. GB of 1024³ like Activity Monitor. The swap pair has two decimals under 10 GB, one from 10 GB, none from 100 GB, so the line never reaches its chart |
| Disk | "read" / "write" speeds; "47.5 GB free", amber / red with the disk's `strain` (the same verdict as DISK LOW / FULL) |
| Network | "in" / "out" speeds |
| Energy | "W for Mac": the whole Mac's power draw, from the battery's own meter; fan rpm ("off"; left out on Macs with no readable fan); while plugged in "To battery 54 W" ("Battery full" or "Not charging" at 0). The charger's output is the two added together. No battery %. Macs without a battery show the energy impact score instead: no unit, 100 ≈ one CPU core fully busy, the same score as the process list's Energy column |
| Dock | Only while the Anker dock is plugged in (the row appears and goes by itself when it is plugged in or out, no restart). A panel under Energy: the label "Dock" with the link to the Mac under it ("USB-C 10 Gb/s"), then four lines: **Display** ("KG271U N3 · 144 Hz"; "· 60 of 144 Hz" with the rate amber when it is under the top rate at that size; a long name gives way with "…"), **Ethernet** ("No cable", or "1 Gb/s", amber under 1 Gb/s), **Power** ("Own charger", or "Charging Mac, 90 W" only when the dock's own port wins as the power source), **USB** ("3 devices": what is plugged into the dock, not its own chips). Stats only, amber only where a number is under what the hardware can do |

Under the rows, **Memory by app**: the top five by memory. A loose process says in gray who started it
("Claude Code · folder", or an app); `node` / `python3` / `ruby` / `bun` / `deno` are named after their script. Each
Claude Code session's dot is its own model, read from that session's own transcript (Opus violet, Sonnet orange,
Haiku teal, Fable pink; gray when not known). Then Open Vitals (⌘O), Help (⌘?), Quit Vitals (⌘Q).

### Window (⌃⌥⌘V from anywhere, or Open Vitals)
- **Dock row** (only while the dock is plugged in), under Energy: the label with "Anker · USB-C 10 Gb/s", then four stats, each a small gray key, a value and a small gray line: Display ("144" Hz, "KG271U N3 · 2560×1440"; "60" amber with "Hz of 144"), Ethernet ("No cable", "Wi-Fi is carrying traffic"; or "1" Gb/s, "Full duplex · Realtek"), Power ("Own charger", "68 W, not through the dock"; or "Charging Mac", "90 W in") and USB ("0" devices, "Dock link 10 Gb/s").
- The same six chart rows in the same order, with every number (the window's Energy shows "To battery" in place of
  "Time left" while plugged in).
- **5 min / 1 hour / 12 hours**: the longer ranges have a point a minute, with gaps where the Mac slept or Vitals
  wasn't running.
- **Process list**: every process, helpers under their app, Claude Code sessions under one Claude Code row. Root's
  and other users' processes show their owner but "–" for memory and CPU (macOS won't give those numbers to a
  non-admin app) and sort last. Quit is offered only for your own processes, never for Vitals itself, pid 1 or the
  Claude Code group; it asks first and sends a polite quit (NSRunningApplication.terminate or SIGTERM, never
  SIGKILL), and only if the pid still started when the row says.

### Menus, login and sampling
- **Right-click or ⌃-click** the item: About Vitals, Open Vitals (with ⌃⌥⌘V, or a line saying another app or a macOS
  shortcut has it; the shortcut is tried again each time the menu opens), Vitals Help, Open at Login, Quit Vitals.
- **One copy**: a Vitals started while another is already in this user's menu bar quits at once, quietly, before it
  makes a menu bar item or touches the history file (`AppDelegate.olderCopy`; the newer of two steps aside).
  Command-line runs (`--dump`, `--render`, `--soak`, `--selftest`) don't count and aren't stopped.
- **Open at Login**: Vitals turns it on by itself the first time the installed copy in /Applications runs, unless
  you unticked it (`loginTurnedOffByUser` in UserDefaults); if macOS wants your OK, the item reads
  "Open at Login (allow in Settings…)" and opens Login Items in System Settings. The item is grayed out in any copy
  that isn't /Applications/Vitals.app, so a test build can't put itself in Login Items.
- **Sampling**: every 2 s while the Mac is awake, lid shut or screen locked too, so the charts have no gap when you
  come back. Only another user's session in front slows it to once a minute.
- **History**: the installed app keeps the 1-hour / 12-hour charts across restarts in
  `~/Library/Application Support/Vitals/history.json` (about 60 KB; written at most every 5 minutes, on quit and
  before sleep; points 12 hours old or more are dropped). The time Vitals wasn't running shows as a gap. Test builds
  and every command-line mode keep history in memory only. A file saved by a newer Vitals (a higher `version`) is
  never read or written over: that copy keeps its charts in memory. The "today" disk and network totals keep their
  midnight baseline in UserDefaults (`dailyBaseline`).
- **Clocks**: speeds, gaps and the once-a-minute checks are timed on `Sampler.clock()` (it counts time asleep and
  ignores date changes), so setting the clock doesn't wipe a chart. The snapshot's time, "today" and the 12-hour
  chart's minutes go by the date. A counter that goes down (a network adapter or drive that came back) gives no
  speed for that sample instead of an absurd one.
- **Windows**: the first time, the window and Help open centred on the screen the mouse is on, no bigger than it;
  after that, where they were last (placed again if that display is gone). A page whose web process ends (macOS
  takes it back under memory pressure) loads again by itself.

## Build

```bash
scripts/build.sh            # builds ~/Library/Caches/VitalsBuild/Vitals.app (VITALS_SCRATCH=<dir> to build elsewhere)
scripts/build.sh --install  # replaces /Applications/Vitals.app and opens it
```

- Needs macOS 14+ and the Xcode command line tools (Xcode 26+ for the Dark mode icon; without it the app keeps the
  light `.icns`).
- The build lives in ~/Library/Caches so Spotlight doesn't index a second copy of the app.
- `--install` first makes a full copy of the new build next to the cache, so a copy that fails half way changes
  nothing. Then it quits the running Vitals the normal way and waits up to 10 s; if it hasn't quit, it stops with
  nothing changed. The new app goes into /Applications in one move. It starts the new copy in the background
  (`open -g`), tries again for a few seconds if macOS isn't ready (error -600 right after the old copy quit), and
  ends with an error unless exactly one Vitals is running from /Applications.
- The version and build number are checked, and the three pages looked for, before the build starts. The app icon
  is only redrawn when its drawing changed. Any argument but `--install` is refused.
- `sample.js` (the browser's fake feed) is left out of the app, and the build stops if a page is missing.

## Test without opening anything

Everything here runs off screen; never test on the installed app (see CLAUDE.md).

```bash
Vitals.app/Contents/MacOS/Vitals --dump                                         # one snapshot as JSON
Vitals.app/Contents/MacOS/Vitals --dump --bench                                 # ...and what one sample costs
Vitals.app/Contents/MacOS/Vitals --selftest                                     # baseline, busy-clock, model-dot, icon and sampler rules (~25 s)
Vitals.app/Contents/MacOS/Vitals --render window renders/window-dark.png dark   # page to PNG, off screen (window, popover, help, menubar)
Vitals.app/Contents/MacOS/Vitals --render window out.png light --warm 40        # ...after 40 s of live samples
Vitals.app/Contents/MacOS/Vitals --soak 6 window                                # live page off screen, memory every 30 s (--soak alone: 6 min, window)
Vitals.app/Contents/MacOS/Vitals --dump --fake-dock busy                        # a made-up dock (none | today | busy | look) in the dump; also with --render. Testing only
Vitals.app/Contents/MacOS/Vitals --login-status                                 # Open at Login's state: enabled, requiresApproval, notRegistered or notFound
Vitals.app/Contents/MacOS/Vitals --status-log [--status-test]                   # a real menu bar copy, logging its width (quit the installed one first, or it exits 1)
```

A wrong or missing argument prints what is wrong and exits 2 (`Flags.problem` in main.swift): an option Vitals
doesn't know (a typo, or one from a newer build), `--bench` / `--warm` / `--status-test` without their mode, two
modes at once, a page that doesn't exist, a look other than light or dark. None of them can start a second copy
in the menu bar or a render that can't work. `--fake-dock <none|today|busy|look>` goes with `--dump` or `--render` and fakes the Dock row (Dock.swift); it needs one of the four states. A new option must be added to `Flags.known` (and to `Flags.modes` or
`Flags.companions`).

The pages can be checked without the app, in headless Chromium with fake snapshots (needs Node and Playwright):

```bash
node scripts/test-pages.js     # window and drop-down: charts and readouts after a gap, hover labels, row order, colors, nothing cut off, no page errors
node scripts/test-help.js      # Help: links and section ids, "Yours" values ("–" when missing), the "now" card, fit at 760 and 520 px, both pictures
```

What the fit checks guard, and what to add when a number changes:
- **Window**: stats and table columns have fixed widths, so every number has to fit the widest it can get. The tests
  feed huge values (loads over 100, 100+ GB of swap, TB totals, 999.9 MB/s) at the minimum width (1100), just past
  the narrow layout (1181) and wide (1680), light and dark, and fail if a stat or table number is cut off, a label and
  its value touch, or the big number's caption ends less than 16 px before the next column. A new stat or number
  format needs its widest case in `heavy()`.
- **Drop-down**: each row is a chart and a 128 px column of right-aligned lines; a line has 114 px (less 10 px
  padding and 4 px clear of the chart). The tests feed the widest value each line can print (swap from 9.99 to over
  100 GB, RAM 127.9 / 128 GB, CPU at 100, 999.9 MB/s and 1.0 GB/s, 999.9 GB and 1.82 TB free, 140 W, a 13,517 rpm
  fan, the energy score), light and dark, and fail if a line starts less than 4 px after its chart, is cut off, or a
  row is not 52 px. A new line or number format needs its widest value in `fills` (or `swaps`).
- **Drop-down, spacing**: the right-hand lines have fixed heights (17 / 15 / 13 px, 2 px apart) and keep 2 px or
  more from the row dividers; with fixed line heights below the charts too, the drop-down is 601 px long with the
  sample feed in any font.
- **Both pages, work per tick**: a 2 s update that changes nothing adds no elements (`Vitals.html` / `Vitals.text`
  in app.js write only what differs from what they last wrote; the window's table touches only changed cells). No
  page throws when a field, a block or a chart series is missing. `sample.js` must carry exactly DATA.md's fields.
- **Dock row**: the drop-down's four lines and the window's four stats at their widest (a 56-character monitor name,
  "120 of 240 Hz", "2.5 Gb/s", "Charging Mac, 240 W", 127 devices; `WIDEST_DOCK`, also in `heavy()`): all of a value
  shows, a long monitor name gives way with "…", nothing touches its key or the next stat. The row is there only with a
  `dock` in the snapshot and goes at the next update without one; amber only on the Hz or the speed under its best.
- **Both pages**: the order of the rows (CPU, GPU, Memory, Disk, Network, Energy), that each row has its own chart and
  numbers, and that strained memory colors the Memory row and no other (the window also at every range's hover).
- **Help**: a new section needs a sidebar link (`data-to`) in the same order; a new "Yours" value needs a
  `data-y` slot and a function in `Y` that returns null when the feed lacks it. Never rename a section id: code and
  other pages may link to it (`openHelp(section:)`, `data-section`, `help.html#id`).

In a browser, the pages render `sample.js`: `?still` stops it ticking, `?gaps` / `?fresh` show gaps and a fresh
start, `?disk=warn` / `?disk=crit` a nearly full disk, `?dock=today|busy|look` the Dock row (no dock without it), `?theme=light|dark` forces a look, and
`window.html?range=1h|12h` opens the window on that range (the app never sets it).

## Layout

- `Sources/Vitals/`: the Swift app.
  - Sampling: `System`, `Devices`, `Dock` (the Anker dock: plug and unplug events, its display, cable, power and USB devices; read-only), `Fan`, `Processes` (process rows, grouping, Claude Code sessions and their
    models), `Sampler`, `LongHistory` (the 1-hour / 12-hour charts and history.json).
  - The menu bar item, drop-down and windows: `AppDelegate`, `StatusIcon` (the picture and `Judge`), `Web` (pages
    and their message bridge), `Hotkey` (⌃⌥⌘V).
  - Command-line modes: `main` (options), `Dump`, `Render`, `MenuBarPreview`, `Soak`, `SelfTest` (plus
    `SelfTest+Sampling`, `+Shell`, `+Icon`, `+Dock`, one per area).
- `Resources/`: the pages (`window.html`, `popover.html`, `help.html`; shared `app.css` and `app.js`), `sample.js`
  (the fake feed a browser gets) and the two menu bar pictures Help shows.
- `scripts/`: `build.sh`, `test-pages.js`, `test-help.js`, `icon-preview.sh [out-folder]` (renders both app icon looks
  with Icon Composer's `ictool`, no window).
- `docs/HISTORY.md`: the dated log of every change before 2026-11-10. `docs/shots/`: drop-down and window renders
  from the Mac, light and dark (`--render ... --warm 40`).
- `icon/make-icon.swift`: draws `icon/icon-1024.png` (light), `icon/icon-1024-dark.png` (Dark mode, "Graphite") and
  the gauge layers in `icon/Vitals.icon/Assets/` (the last two are not committed; build.sh draws them when missing).
  `build.sh` compiles `icon/Vitals.icon` (Icon Composer format) with actool, so on macOS 26+ Finder and the Dock show
  the Graphite icon in Dark mode. After editing the script: `swift icon/make-icon.swift --force`.
- `Support/Info.plist`: the app's Info.plist and the one place the version lives.

## Versions
Two numbers ("1.3"); the build number is major × 100 + minor (1.3 = 103, 2.0 = 200), and build.sh refuses a pair
that doesn't fit. About reads it from the bundle ("Version 1.3", no build number). Each release is tagged (`v1.3`).
