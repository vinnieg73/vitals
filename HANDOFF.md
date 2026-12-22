# Vitals — handoff

_Dock row work (branch `dock-row`, uncommitted, version 1.5) is in the first section below. Older header, last updated 2026-12-18 UTC (the evening of 2026-12-17 in New York) by Claude (thread "Revamp Vitals with
Fable"): **version 1.4 is merged to `main`, tagged `v1.4` and installed**, on Vinnie's typed words ("Commit, push,
merge fable-revamp into main, tag v1.4 and install Vitals 1.4."). Nothing is half done. Still owed: Vinnie's look at
a few things only his real screen shows, and the CPU check in a light menu bar (see "The install of 1.4" and
"Vinnie still owes a look"). The next version is 1.5 (build 105). The branch `fable-revamp` is still there, here
and on GitHub, fully merged; deleting it is Vinnie's call._

## The Dock row (branch `dock-row`, version 1.5 / build 105, committed f0c61d9, pushed, INSTALLED 2026-12-22 UTC, the evening of 2026-12-21 in New York)
Vinnie picked mockup option 1 ("Four plain lines"). A Dock row shows only while the Anker dock (USB 291A:010C) is
plugged in: under Energy in the drop-down (a panel, "Dock" + "USB-C 10 Gb/s", four lines: Display, Ethernet, Power,
USB) and in the window (a slim row, four stats). It is also a `dock` object in `--dump` (absent when unplugged; see
DATA.md). **Vinnie said "i allow it" and I committed (f0c61d9), pushed `dock-row` and installed 1.5.** Not merged to `main`
and not tagged `v1.5`: that still needs his word. The branch name `dock-row` stays on GitHub until he decides.
Idle CPU of the installed 1.5 (top, 6 samples 10 s apart, Mac at load 25 to 60 from other jobs): 0.6 to 1.4%, average
0.83%; the installed 1.4 read 0.6 and 0.8 an hour earlier. Not conclusive on a busy Mac: re-check when the Mac is calm
(more than +0.1% over ~0.6% is a bug; with no page showing the dock isn't read per sample).

**What it does**
- `Sources/Vitals/Dock.swift`: plug and unplug come from IOKit notifications on a private queue (no polling, a burst
  of events is one rescan after 0.4 s). Unplugged: nothing is kept. Plugged: the layout (display, USB devices, link
  speed, network card name) is read on each change; per sample only the cable state (one `SIOCGIFMEDIA` ioctl, 0.4 ms)
  and the winning power source are read. The display is re-read only when CoreGraphics says the screens changed.
- **Read-only, and never the dock's serial port or AnkerDockManager.** It doesn't need AnkerDockManager or its log.
- The sampler reads it only while a page shows (and at the first sample). `Dock.swift`'s pure parts are unit-tested.
- Pages: `Vitals.dock(s)` in app.js shapes it for both pages; sample feed `?dock=today|busy|look`; Help has a Dock
  term list and the "Yours" values (`Not plugged in` when there is none).
- Hidden test flag `--fake-dock none|today|busy|look` (with `--dump` or `--render` only; exits 2 otherwise). In
  `Flags.known`, README and the unknown-flag rules.

**State of the checks (Mac, cache build, 2026-12-21 evening)**
- Build 0 warnings. `--selftest` 249 pass (226 on main, +23). `node scripts/test-pages.js` 210 pass, 0 fail.
  `node scripts/test-help.js` 82 pass. Unknown flag, `--fake-dock` alone and `--fake-dock nope` all exit 2.
- `--dump --bench` (3 runs each, Mac at load 16 to 24, other jobs running): without process rows 0.7 to 0.8 ms a
  tick on 1.4 and 0.8 to 1.2 ms on this build: at worst 0.4 ms more per 2 s tick, about 0.02% of one core, well
  under the +0.1% limit (that path reuses the cached dock reading and doesn't run the dock read). With process rows
  29 to 33 ms against 33 to 44 ms (this is where the 0.4 ms dock read runs; the spread between runs is bigger than the
  difference). The real idle CPU after install is NOT measured yet (a second menu bar copy quits while the
  installed one runs): check it after installing (Vitals idles ~0.6% of a core; more than +0.1% is a bug).
- Renders (hidden `--render`, light and dark; the pictures are in the ignored `renders/dock/`):
  today's REAL state, no fake flag: `real-{popover,window}-{light,dark}.png`. Made-up states:
  `r-{popover,window}-{today,busy,look}-{light,dark}.png` (`today` there is the fake copy of today's state).
- Page tests also cover a dock with the Mac on battery ("On battery", both pages; added after review).

**Verified on the real dock vs only on made-up data**
- Real (also rendered through both pages, light and dark): the dock is found (on Port-USB-C@1), the display on the dock (KG271U N3 2560x1440, 144 of 144 Hz), the
  Ethernet card (1000 Mb/s full duplex, Realtek, cable in), link 10 Gb/s, Anker, power "own" (MagSafe wins), 0 devices.
- Fake data only: unplug and replug while running, "No cable", the dock-charging path (never seen on real hardware:
  `Charging Mac, 90 W` is decided by matching the winning source's port type and number to the dock's port), busy and
  needs-a-look states, a long monitor name.

**Gotchas**
- A USB device's parent in the IOService plane is a port node, not the controller; see the CLAUDE.md lessons.
- Today's real state shows "1 Gb/s" because the cable is in now. It was "No cable" when the note was written.
- A page class named `.c` is the red class; the window's Dock cells use `.st`. The tests select `.pch` and `#scope .ch`,
  so don't reuse those names.

**Open decisions (Vinnie's)**: merge `dock-row` into `main` and tag `v1.5` (installed already). Whether the dock
row should also show a second dock or other docks (not asked; only the Anker is matched).

## The 1.4 revamp (merged to main as 74169cb, 2026-12-18)
Vinnie asked for a "Fable revamp": five Opus helpers, one area each, every change read by the lead (Fable) before
it was merged into the branch. Core feel and every decision in "Decisions Vinnie already made" are unchanged.

**State of the checks**
- Cloud (Linux, headless Chromium): `node scripts/test-pages.js` 148 pass, 6 fail; the 6 are the Linux font-width
  case "'_windowserver' needs 89.1, has 90.0" that passes on the Mac (main had 124 pass and 10 such failures
  here; 4 of them are now fixed for any font). `node scripts/test-help.js` (new) 80 pass.
- Mac (2026-12-18, cache build, everything hidden; the installed 1.3 kept running untouched): **the branch built
  first time with 0 warnings and every check passed with no Swift or page fix needed.** `--selftest` 226 pass
  (180 on main). `node scripts/test-pages.js` 154 pass, 0 fail (the 6 Linux font cases pass here).
  `node scripts/test-help.js` 80 pass. Window, drop-down, Help and menu bar rendered light and dark with no page
  errors, each looked at beside the same render from the 1.3 build: nothing worse, nothing cut off.
- `--dump --bench`, three runs each, about 610 to 630 processes: **without process rows 1.5 to 1.7 ms a tick on
  1.3, 0.5 ms on 1.4** (0.08% to 0.03% of one core: what the menu bar alone costs). With process rows 19.1 / 22.6 /
  25.9 ms on 1.3 and 18.0 / 19.6 / 21.5 ms on 1.4: the same within the noise (the Mac was busier during the 1.3
  runs, load average 11.5 against 4.7). Resident 29 to 31 MB both.
- `--soak 6 window` on 1.4: app 18.2 MB at the start, 29.8 MB at 30 s, 24.4 MB at 6 min (flat). Page 62.8 MB at
  30 s, 100.0 MB at 4.5 min, 101.5 MB at 6 min, still creeping about 1 MB a minute at the end: the same as the
  2026-11-10 soak (72 to 100.6 MB), so not new, and still only checkable for real in a window left open.
- One change made on the Mac: **the dial's needle is 0.3 pt shorter** (`r - 2.4` for `r - 2.1` in
  `StatusIcon.drawDial`). At 2x the needle's round tip ran into the arc at every angle; now a clear pixel
  separates them. It changes every dial a little, calm ones too; one line to put back if Vinnie prefers the old
  needle. The other proposed tweak (the dial names' baseline, 19.6 to 19.5) was dropped: AppKit already puts a
  text baseline on a whole pixel, so the picture came out pixel for pixel the same.
- Redrawn with the final build: Resources/menubar-states-{light,dark}.png (same 9 states, same 2208 x 198 px;
  captions now say strained / critical) and docs/shots/strip-{popover,window}{,-dark}.png (`--warm 40`).

**What changed, by area** (commit messages have the detail)
- *Sampling and data*: with only the menu bar showing, the process rows' page data is built once per read, not
  every 2 s. A counter that goes down gives no speed instead of an absurd one; per-core CPU ticks count across
  their 32-bit wrap. Time between samples goes by `Sampler.clock()`, so changing the date no longer wipes the
  5-minute chart or stalls the once-a-minute checks. A history file saved by a newer Vitals is never written
  over. DATA.md checked field by field (one error: `healthPct`).
- *Menu bar item*: a CPU or GPU dial that was amber before a sleep starts gray after it. DISK LOW no longer
  flickers to the dials when free space can't be read for a minute. The takeover pictures are drawn once and the
  button is only given an image when it is a different one. Tooltip and VoiceOver text in plain words ("Mac hot",
  "disk space low", "disk almost full"). The gray dials beside an amber or red one are one even tone (the hub
  drew darker). Help's picture captions say strained / critical.
- *Drop-down and window*: a 2 s tick only touches what changed (10.2 ms to 3.7 ms a tick in Chromium; "Memory by
  app" was rebuilt every tick). The drop-down's right-hand lines keep clear of the row dividers. Model dots give
  way to the name, whole dots only. Process names line up with the page, helpers are indented. Search field has
  a focus ring, the range switch a raised button. Type to search. ⌘⌫ in the search field deletes text (it opened
  "Quit ...?"). Rows with no number sort last both ways. The hover time hides the axis label under it.
  `?range=12h` for previews. The quiet gray text is darker / lighter for contrast (own commit, can be dropped).
- *Help and docs*: Help rebuilt with the menu bar picture first: one card per state with "What it means" and
  "What to do", the card for the state showing now marked "On your menu bar now"; new sections for the drop-down,
  the window, the process list, menus; every number explained with a live "Yours" value. README split into
  sections, CLAUDE.md grouped by topic. New `scripts/test-help.js`.
- *App shell and safety*: a wrong or missing command-line argument exits 2 with a message. A second Vitals in
  the menu bar quits by itself. Page messages only from the app's own pages; a pid must be a whole number; a page
  whose web process dies loads again. Windows first open on the screen in use; standard menu items; About in the
  right-click menu; the shortcut is retried when that menu opens; Open at Login is grayed out outside
  /Applications. build.sh --install can't leave a half-installed app and waits for the old copy to quit.

**Mac checks** (beyond build, selftest and page tests; done 2026-12-18 except the last)
1. Page messages still arrive (`PageBridge.trusted`): yes. `--render popover` takes 4.5 s on this Mac, the same
   as the 1.3 build (4.5 s; window and Help 4.1 to 4.2 s on both). The 6 s fallback would make it 8 s or more. ("About
   2 s" was a guess: the first sample, the web process starting and the fixed 1.9 s of waits come to about 4.5 s.)
2. One copy: the cache build started plainly while the installed 1.3 ran quit by itself in 0.09 s, exit 0, with
   "another copy is already running (pid ...); this one quits"; with `--status-log`, 0.08 s and exit 1. `--render`,
   `--soak`, `--dump` and `--selftest` all ran beside the installed copy, which kept its pid throughout.
3. `--render menubar` against the 1.3 pictures, pixel by pixel and by eye, light and dark: before the needle
   change only the captions and about 90 px at the hubs of the gray dials beside a colored one differed (the
   darker blot is gone); the calm state and the four heat / disk states were identical. Both files then redrawn
   (after the needle change, which touches the five dial states).
4. `--selftest`: "clock: ... counts time asleep" passes, and so do the hotkey retry check and the "same picture"
   check. No check had to be changed.
5. Help in the real web view, all 10,855 pt of it at 760 pt wide and 13,674 pt at 520 pt, light and dark (a
   scratch tool, renders/helpshot.swift, not in the repo: it scrolls `main` a screen at a time, photographs each
   and runs test-help.js's "nothing runs off the side" check in WebKit): nothing runs off the side, no page
   errors, all 29 "Yours" values filled from a live snapshot, the nine cut-outs centred in their frames with no
   neighbour showing, the "On your menu bar now" card marked, the narrow layout stacks picture over text. The
   drop-down is 601 pt long with this Mac's live numbers, before and after. Not checkable hidden: the sidebar
   following the scroll (see CLAUDE.md, "Help": no animation frames off screen); Chromium checks it.
6. `--dump --bench` before and after: the "without process rows" figure dropped from about 1.6 ms to 0.5 ms.
7. After the install (done 2026-12-18 UTC, see "The install of 1.4" below): one copy running, charts kept, CPU in
   a dark menu bar 0.57% of one core. Still owed: the same CPU check in a light menu bar (his appearance was Dark
   and is not mine to switch) and his look at the new needle on the real menu bar.

**Left for Vinnie to decide** (not done)
- Menu bar colors per appearance: amber is weak on a light menu bar (1.95:1) and red on a dark one (2.9:1).
  Using the pages' colors per appearance fixes both but undoes "same colors on both bars" from 1.2.
- Should a red RAM dial beat an amber DISK LOW? Today DISK LOW hides the dials even when memory is critical.
- A "Couldn't quit X" message in place of the beep when a quit is refused.
- Per-process speeds on the first tick after a page opens are averaged over the time it was closed; "–" for one
  tick instead?
- If he removes Vitals in System Settings, Login Items, the next launch may add it back (to check on the Mac).

**Ideas not built**: Home / End / Page keys in the process list; a clear button in the search field; a thinner
12-hour chart line; the page telling Swift its height (Swift asks every tick while the drop-down is open); fewer
system calls per process row; sending the drop-down only the rows it draws; a 30 s hold for MAC HOT.

## What it is
A menu bar app for Vinnie's Mac that shows what Activity Monitor shows with every stat up front: three dials in the menu
bar (CPU, GPU, RAM), a drop-down with six small charts and "Memory by app", and a full window with the same charts
(5 min / 1 hour / 12 hours) plus every process. README.md says how it works and how to build and test it; DATA.md is
the data the Swift side sends the pages; CLAUDE.md holds the lessons learned; docs/HISTORY.md is the dated log of
every change before today.

## Where things stand (main, version 1.4)
- Repo: PRIVATE github.com/vinnieg73/vitals. `main` is 1.4; the branch `fable-revamp` (8957125) is fully merged
  into it and kept. Tags `v1.0` (3b3e107), `v1.1` (eae5163), `v1.2` (b8028e6), `v1.3` (48caca8) and `v1.4`
  (74169cb, the merge commit). All pushed.
- Version 1.4 (build 104) is the revamp: every commit of `fable-revamp`, the last being 8957125 "1.4: Mac build
  results, shorter dial needle, redrawn menu bar pictures", merged with a merge commit (74169cb).
- Installed: /Applications/Vitals.app, version 1.4, build 104, built from the commit tagged `v1.4`. Opens at login
  by itself.
- Checks on the tree that was merged (2026-12-18, Mac): clean build 0 warnings, `--selftest` 226 pass,
  `node scripts/test-pages.js` 154 pass, `node scripts/test-help.js` 80 pass.

## The install of 1.4 (2026-12-18 UTC, 22:00 on 2026-12-17 in New York)
- `scripts/build.sh --install` from `main` at 74169cb ended with "Installed to /Applications/Vitals.app (one copy
  running)" on the first try. One Vitals process, from /Applications (pid 51208 at the time); its Info.plist says
  1.4 and 104, and its program file is the same, byte for byte, as the cache build's.
- CPU of the installed copy, dark menu bar, only the menu bar showing as far as a hidden check can tell
  (`top -l 14 -s 5`, started 11 s after launch): 0.2 to 1.0% of one core per 5 s sample, and 0.38 s of CPU time in
  67 s, which is 0.57% of one core. A second minute two minutes later: 0.35 s in 61 s, 0.57% again (load average
  2.7). 21 to 22 MB. No redraw loop. (1.3 measured 0.6 to 0.9% the same way.) **Not measured:
  a light menu bar.** His appearance was Dark with no automatic switch; the redraw loop of 2026-10-19 only showed
  on the real menu bar, so this is worth one look when he is next in Light.
- Charts kept: ~/Library/Application Support/Vitals/history.json was version 1 with 720 rows before (127,821
  bytes, newest minute 02:55 UTC) and after (127,869 bytes, newest minute 02:59 UTC); the old rows carried over
  (715 of the 716 that overlap are identical; the one that differs is the minute that was still filling). The 1.3
  copy saved it as it quit (21:59:47 local).
- 1.4 writes it: its first 5-minute save came at 22:04:49 local, 5 min 2 s after it started. Still version 1, 720
  rows, newest minute 03:04 UTC, no empty minute across the install, 710 of the 711 overlapping old rows identical.
- `/Applications/Vitals.app/Contents/MacOS/Vitals --dump` works beside the running copy (exit 0, a full snapshot,
  the running copy kept its pid). The snapshot has no version field, so "it is 1.4" rests on the Info.plist and the
  matching program file, not on the dump.
- The older tags are lightweight (plain) tags, so `v1.4` is one too.

## Version 1.3 (2026-12-15, what main was before the revamp)
- Version 1.3 (build 103) is two commits, so the second can be reverted on its own: c0b9441 "Version 1.3: the
  drop-down's rows follow the dials" (Vinnie's request) and 48caca8 "Version 1.3, window: chart rows in the
  drop-down's order" (the project assistant's call, which he let ship). Everything Vinnie has asked for is in.
  Nothing is half done.
- Checks on that tree (2026-12-15, cache build, version 1.3): clean build 0 warnings, `--selftest` 180 pass, page
  tests 134 pass, window / popover / help / menubar rendered light and dark with no page errors, an unknown option
  (`--scan`) exits 2, `--dump --bench` 38.2 ms CPU per tick (1.91% of one core) on a busy Mac (1,491 processes, two
  builds running; no Swift changed since 1.2, which measured 28.1 ms). (At the v1.2 tag: 180 selftest, 110 page tests.)
  The build, the selftest and the page tests were run again on the committed tree (48caca8): the same counts.

## The install of 1.3 (2026-12-15)
- `scripts/build.sh --install` ended with "Installed to /Applications/Vitals.app (one copy running)" on the first
  try. One Vitals process, from /Applications; its Info.plist says 1.3 and 103.
- CPU of the installed copy (`top -l 7 -s 10`), dark menu bar, dials showing with an amber RAM dial, load average
  about 6.5 to 9: first minute 0.6 to 0.7% of one core, then one 10 s sample at 3.8% with memory up from 25 to
  32 MB; second minute 0.6 to 0.9% (0.54 s of CPU time in the 60 s), 26 MB. The log shows the app's web page
  process being let go at 20:57:07, about a minute after that one high sample, which fits the drop-down having
  been opened then (its page is released a minute after it closes). No redraw loop.
- `--dump --bench` again on the cache build after the install: 38.5 ms CPU per tick (1.92% of one core), slowest
  tick 66 ms, with a load average of 6.6 / 11.8 / 18.4 and 1,481 processes. The 28.1 ms of 2026-12-14 was with
  1,120 processes; the cost is per process row, and 28.1 x 1,481 / 1,120 is 37 ms. So the higher number is the
  bigger process list (and a busy Mac), not this change: no Swift code changed between 1.2 and 1.3.
- The disk had 26.9% free, so the "DISK LOW" picture of 1.2 has still not been on the real menu bar.

## 2026-12-15 version 1.3: rows in the dials' order (shipped)
Vinnie: the dials read CPU, GPU, RAM left to right, so the drop-down should read CPU, then GPU, then RAM top to
bottom ("I think that flows better with what we're trying to show there"). Memory used to be first.
- **Drop-down** (Resources/popover.html): the six rows are CPU, GPU, Memory, Disk, Network, Energy. Only the order
  changed: every row keeps its name ("Memory" stays "Memory"), numbers, colors, chart type and 52 px; the
  drop-down is 601 px long with the sample feed before and after; "Memory by app" is where it was.
- **Rows are wired by name now, not by place.** The page used to pair charts, data and the memory strain color
  with rows by position (`specs[i]`, `plots[i]`, `data[i]`, `i === 0` meaning memory). Each chart is now found from
  its row's id (`SPECS`, `ROWS`, `data.mem`), and only `mem` is colored by strain. Moving a row again is an edit
  to the HTML alone.
- **Window** (Resources/window.html), the same order for its chart rows: this was the project assistant's call,
  not Vinnie's words, kept apart so it can be dropped. The readouts were reached by place too (`CH[0]` ... `CH[5]`);
  they are reached by name (`BY.mem`, `BY.energy`). GPU keeps its slim 44 px row, the others 68 px; the block of
  charts is 384 px high as before. With the sample feed every row's readout text is the same as before the move,
  on both pages.
- **One-pixel side effect, both pages**: the first row has no line above it, so its chart is 1 px taller than the
  others. That was Memory's chart; now it is CPU's.
- **Page tests: 24 new (134 in all)**, light and dark. Drop-down (14): the order; each row has its own chart type
  and numbers; six rows of 52 px, 601 px long, "Memory by app" under them; strained and critical memory and swap
  color the Memory row (number, swap line, chart) and no other row; nothing colored when nothing is strained.
  Window (10): the order; each row's chart type, scale, first stat and height; the strain colors (number,
  Pressure, Swap, chart, hover label) on Memory and no other row; the hover label of every row is its own kind of
  value at 5 min, 1 hour and 12 hours. The 1.2 fit checks pass unchanged (they find rows by name).
- **The tests were shown to catch the mistake**: with strain tied to the first row again (the old `i === 0`),
  3 tests fail on the drop-down and 4 on the window. Honest limit: tying strain to the wrong row cannot color a
  CPU, GPU, Disk, Network or Energy chart (only a "level" chart takes colors), so that mistake shows as Memory
  losing its amber, which is what the failing tests report.
- Help says the order (menu bar icon section); README and DATA.md too. The glossary in Help ("What the numbers
  mean") was left as it is: it is a list of terms that starts with memory, not a list of the rows.
- Pictures redrawn with `--render ... --warm 40`: docs/shots/strip-popover{,-dark}.png and
  strip-window{,-dark}.png. Help's two menu bar pictures did not change (byte-identical to a fresh render).
- Looked at, in the real web view with this Mac's real numbers, light and dark: the drop-down and the window both
  read CPU, GPU, Memory, Disk, Network, Energy, and the amber band and amber numbers are on the Memory row only.
- Not seen on his real screen by anyone but him: only he can look at the installed drop-down.

## The install of 1.2 (2026-12-14)
- `scripts/build.sh --install` ended with "Installed to /Applications/Vitals.app (one copy running)" on the first
  try. One Vitals process, from /Applications; its Info.plist says 1.2 and 102.
- CPU of the installed copy over 60 s (`top -l 7 -s 10`), dark menu bar: 0.8 to 1.0% of one core (0.60 s of CPU
  time in the 60 s), 24 MB. No redraw loop (that was about 95%). What the icon showed then: the three dials with
  an amber RAM dial (memory and swap strained), which redraws when a needle moves. 1.1 measured 0.5 to 0.9% on
  2026-11-10 while it showed the still amber drive.
- **The new takeover picture has still not been on the real menu bar.** The disk had 19.4% free at the install
  (96.2 GB of 494 GB), so the dials showed, not "DISK LOW". Its CPU on the real bar, in light and in dark, is
  still to measure the next time the disk drops under 10% free or the Mac runs hot. A light menu bar was not
  measured either (his appearance was not switched to test it).

## 2026-12-14 version 1.2, part 1: the drop-down's swap line fits (shipped)
Vinnie's screenshot of the installed 1.1 drop-down: "Swap 11.19 / 12.00 GB" ran over the end of the Memory chart.
- **Cause.** A row's right-hand column is 128 px with 10 px padding, so a line has 118 px. That swap line is
  122.6 px (measured in headless Chromium at the real 356 pt width), so it stuck 4.6 px out to the left. It happened
  whenever swap was 10 GB or more. Only the sample feed's small numbers had ever been checked.
- **Fix, drop-down only** (`pairDecimals` in Resources/popover.html): the swap pair takes its decimals from the
  bigger of the two numbers, the same for both: two under 10 GB ("Swap 6.47 / 8.00 GB"), one from 10 GB
  ("Swap 11.2 / 12.0 GB"), none from 100 GB ("Swap 116 / 117 GB"). A number that would round up to one more digit
  counts as the next size (9.996 reads "10.0"). The window keeps its own format. The column, the font and every
  52 px row are as they were; with the sample feed the page is unchanged.
- **Found by the new check and fixed the same way: the CPU line.** "User 100.0 · Sys 100.0" is 122.0 px (4.0 px
  over the chart), and "User 100.0 · Sys 0.0" was 3 px from it. Now both lose the decimal when either is at 100:
  "User 100 · Sys 0". Under 100 it reads as before ("User 22.4 · Sys 11.1").
- **Widths, before and after** (px; a line may be 114: the column less padding and 4 px clear of the chart):
  swap 11.19 / 12.00: 122.6 → 108.7 ("11.2 / 12.0"); 99.9 / 99.9: 122.6 → 108.7; 116.47 / 117: 136.6 → 102.0
  ("116 / 117"); 3.21 / 12: 115.6 → about 101.7 ("3.2 / 12.0"); 9.99 / 9.99: 108.7, unchanged. CPU at 100 / 100:
  122.0 → 101.3. Every other line already fit: RAM 127.9 / 128 GB 108.3, 140.0 W for Mac 104.2, ▼999.9 MB/s write
  103.3, To battery 140 W 91.4, 1234.5 score 89.7, Memory 99.9 GB 88.8, Fan 13,517 rpm 84.0, 999.9 GB free 74.0.
- **Page tests: 18 new (110 in all)**, light and dark, in scripts/test-pages.js ("popover: no line of a row's
  right-hand column reaches its chart"). They feed the widest value each line can print (`fills`, `swaps`) and fail
  if a line starts less than 4 px after its chart, is cut off, a row is not 52 px or the drop-down changes length.
  One plants a too-long line to prove the check can fail. On the page as it was at eae5163, 8 of them fail (the
  swap fit and format, and the two CPU cases, light and dark).
- In the real web view (`--render popover`, this Mac's real numbers): "Swap 11.6 / 13.0 GB", amber, about 9 pt
  clear of the chart, light and dark.
- Help, README, DATA.md and CLAUDE.md's lessons say the rule.

## 2026-12-14 version 1.2, part 2: the heat / low-disk icon says what it is (shipped)
Vinnie took the amber low-disk drive in his menu bar for a "RAM logo" (the second time he had to ask what it
meant). He was shown four mockups and picked option 1, "Name the symbol" (his message, 2026-12-14: "i like
option 1 because it makes me want to free up the space more so that i see the dials again"). The takeover stays;
it now names itself.
- **The picture** (`StatusIcon.symbol`, StatusIcon.swift): the area's SF Symbol on the left, two short stacked
  words to its right, all one fixed color (amber #E09A1D strained, red #D0342C critical), so it reads the same on
  a light and a dark menu bar. Disk: a drive with "DISK" over "LOW", "DISK" over "FULL" when critical. Heat: a
  thermometer with "MAC" over "HOT", amber or red. Words: system font 7.5 pt semibold, 0.2 tracking, baselines
  at y 9.5 and 17.5 (y down), so the two lines sit evenly around the middle, where the dials sit.
- **Same size as the dials**: every state is one 58 x 22 pt picture (`StatusIcon.size`), so the item's width cannot
  change. `fixedLength` measured 64 pt before and measures 64 pt after, in every state (the 58 pt picture plus the
  button's own 3 pt each side).
- **Placed from the drawing, not the symbol's box.** An SF Symbol's image has empty room around the drawing (the
  drive first came out 15 pt wide in a 20 pt box, with a 7 pt gap to the words). `StatusIcon.glyphs` measures each
  drawing once; the drive is 19.5 x 13 pt, the thermometer about 10.5 x 16 pt, 5 pt from the words, and the
  symbol-and-words group is centered: in the 58 pt picture the disk group runs from about 8 to 50 pt, the heat
  group from about 12.5 to 44.5 pt.
- **These are fixed words, not numbers**: the rule "never text in the menu bar" is now "never a number or other
  changing text" (the file's header comment says so, dated). The button still has no title.
- Tooltip and accessibility label are as before ("... — disk space strained"). When the image is set is unchanged
  (only when the state changes; the light/dark observer only redraws on a real flip).
- **Help's two pictures were redrawn** (`--render menubar` into Resources/menubar-states-{light,dark}.png) and its
  Strained / Critical text names the words. README and DATA.md too.
- **Selftest: 4 new (180 in all).** Each takeover picture is the symbol and two words in one color and nothing
  else; the group sits in the middle with 2 pt or more clear all round; the words are DISK LOW / DISK FULL / MAC
  HOT; every state's picture is 58 x 22 pt; every state measures the same width as the dials; the button has no
  title; every state has its tooltip, also as its accessibility label. (The old picture check drew the image at a
  third of its size in a corner of its bitmap and still passed; fixed. Lesson in CLAUDE.md.)
- Looked at: the menu bar renders at 3x, enlarged 6x and scaled to the real 2x, light and dark. The words are
  sharp and readable at real size and line up with the top and bottom of the drive. Honest notes: amber on a
  light menu bar has less contrast than on a dark one (the same amber the dial names already use); and at 7.5 pt
  the words are small, like the "CPU GPU RAM" names (7 pt).
- **Not checked before the install**: the real menu bar. The redraw-loop check (2026-10-19 lesson) only shows
  there, so CPU is measured after the install (see "The install of 1.2"). Help's icon section in the real web view
  (`--render help` only draws the top of the page); the picture files themselves were looked at.

## 2026-11-10 version 1.1: free space in the drop-down, install retry (shipped)
Vinnie saw the amber drive in his real menu bar and asked what it meant (the disk was under 10% free). The drop-down
never showed free space, so it couldn't say why the icon changed. Offered; he said "go for it".
- **Drop-down, Disk row: a third line "47.5 GB free"** under the two speeds, small and gray like the other rows'
  third lines ("Swap ...", "14 cores", "Battery full"). Amber when the app says the disk is low, red when critical:
  the color is `strain.disk` from the feed (`Vitals.strainCls`), the same verdict that puts the drive in the menu
  bar, so the two can't disagree (in under 10% free, out at 12%; red under 3%, out at 4%). The page has no
  threshold of its own. Numbers only. The number is the window's Free (`F.sizeParts` in app.js, now shared by both
  pages: one decimal in GB, TB from 1,000 GB). Rows are still 52 px and the drop-down the same length in every
  state; with no free-space number in the feed the row is the two speeds, as before.
- **sample.js** shows all three states: plain (calm), `?disk=warn`, `?disk=crit`; it copies the app's rule for
  `strain.disk` like it does for memory.
- **build.sh --install** retries `open -g` (up to 5 tries, 2 s apart) and then ends with an error unless exactly
  one Vitals is running from /Applications. Cause: `open` failed once with error -600 right after the old copy
  quit, leaving the new build installed but nothing running. The retry logic was run with fake `open` / `pgrep`
  (works first time, fails twice then works, fails 5 times, nothing running, two copies): right result each time.
- Version 1.1, build 101 (`Support/Info.plist`), tagged `v1.1`. Next is 1.2 = 102.
- Page tests: 13 new (92 in all), light and dark: the line is there and gray when calm, amber on warn, red on
  critical, no color of its own when the app says ok or sends no verdict, never cut off or out of its row with
  1.82 TB / 999.9 GB / 7.92 TB beside 999.9 MB/s, absent without a number, rows and length unchanged in every
  state; and the three sample states. Looked at: the real drop-down render with this Mac's real numbers
  ("47.5 GB free", amber: 9.6% free) light and dark, and the calm / warn / critical samples in both.
- Help: the icon section says the menu's Disk row shows free space in the same color. DATA.md: who reads `strain`.

## 2026-11-10 window layout fix (shipped)
Vinnie sent screenshots of the installed 1.0 under heavy load (window about 1100 pt wide). Two flaws in the window's
stats, plus what the same check found elsewhere. Nothing else about the look changed: the two lists of small stats
are pixel for pixel where they were.
- **Load: all three numbers always show** (it read "17.9  21.1  …"). Cause: every row of a list shared one label
  column as wide as the longest label ("Processes"), so "Load" wasted room. Now each row is its own line (`.kv div`),
  so a value gets all the room its own label leaves. A load of 100 or more drops its decimal ("118  121  125").
- **Energy: "Power draw, whole Mac" no longer runs into "Battery".** The first column (the big number and its
  caption) is wider: 120 px, 128 px in the narrow layout (window 1180 or narrower); it was 114. The room comes out
  of the chart (6 px, 14 px narrow), so the gap is 19 px at every width for every caption (was 5 px narrow, 13 wide).
- **Big numbers are shortened, never cut** (found by the same check): sizes read in TB from 1,000 GB; the four
  totals for today (read, written, received, sent) drop the decimal from 100 GB; swap has one decimal from 100 GB;
  "Swapped out" reads in TB from 1,000 GB. Vinnie's Mac shows one of these today: "Read today 949 GB" and
  "Written today 172 GB" where it said 949.3 and 172.4 (the old forms had 2 px to spare beside "Written today").
- **Process table** (the real render showed "38.9 MB…" under Net out): Net in / Net out are 86 px (were 80) and
  User is 130 px (was 118, "_windowserver" was cut to "_windowserv…"); the 24 px come out of the Process name
  column. A speed drops its decimal from 100 MB/s, CPU % and energy from 1,000. At the minimum width the Claude
  Code row still fits 23 model dots (was 26).
- A speed of 999.95 MB/s or more reads "1.0 GB/s", not "1000.0 MB/s" (app.js `F.rate` / `F.rateParts`, both pages).
- Page tests: 45 new (79 in all). At 1100, 1181 and 1680 px, light and dark: no stat cut off or crowded with the
  sample feed and with huge numbers (plugged in, on battery, no battery); the Energy caption's gap; the Load cell
  from the screenshot; the table's numbers, a system user's name and 14 model dots. One test plants a too-long
  value and caption to prove the check can fail. All of the fit tests fail on the page as it was at v1.0.
- Not checked in the real web view at 1100 px (`--render` draws 1280 only): there the tests' Chromium stands in.
  The render at 1280 with the Mac's real numbers (loads 32 / 22 / 21) is right, light and dark.
- Worth a look by Vinnie: the window at its smallest size under load (Load's three numbers, the Energy caption).

## Shipped 2026-11-10 (commits, oldest first)
- 15147ad the model dots are each session's own model
- 475e953 heat / low-disk icon with no dot
- b281598 one amber / red verdict for the icon and the pages
- 8a3aaa5 User column for system processes; Quit only for your own
- bca07f7 the 1-hour and 12-hour charts survive a restart
- d271be2 mockups, the original brief and the merged branches removed
- 0a063de version 1.0
Details of each are in the two sections below.

## Vinnie still owes a look (only he can see these on his real screen)
000. After 1.4 is installed (it is): the dials on the real menu bar with the shorter needle; Help's sidebar
   following the page as it scrolls; in the window, the search field's ring, typing anywhere to search, and ⌘⌫ in
   the search field; About Vitals in the right-click menu. And, when the Mac is next in Light appearance, that
   Vitals sits under 1% of a core in Activity Monitor with only the menu bar showing.
00. After 1.3 is installed: the drop-down and the window read CPU, GPU, Memory from the top.
0. After 1.2 is installed: the drop-down's Memory row with swap at 10 GB or more (clear of the chart), and, the
   next time the disk is under 10% free, the menu bar's drive with "DISK LOW".
1. The drop-down's Disk row: "N GB free" under the speeds, amber while the drive icon shows.
2. The window at its smallest size under load: Load's three numbers, the Energy caption.
3. The charts after a restart: quit Vitals and open it again (or restart the Mac), then open the window on 1 hour
   or 12 hours. The old history should still be there, with a gap for the time Vitals wasn't running.
4. The drop-down after the lid has been shut a while: the charts should have no gap.

Seen 2026-11-10 on his real menu bar (his screenshot, he asked what it meant): the new low-disk icon, an amber drive
with no dot. The heat icon and the red (critical) versions have not come up.

Seen 2026-11-10, in a screenshot of the drop-down Vinnie sent a few minutes after the install of 1.0:
- The model dots: 12 dots, 7 pink (Fable) and 5 orange (Sonnet). Checked right after against each running
  session's own transcript: 7 on Fable, 5 on Sonnet, every dot right. The five orange ones have only ever answered
  as Sonnet. (A session that has not answered yet is gray.)
- The Energy row while plugged in: "38.4 W for Mac", "Fan 3,510 rpm", "Battery full" in the drop-down; "On 68 W
  charger" and "To battery 0 W" in the window. As designed.
- The Memory chart had a few short amber stretches while the number was white: the per-point strain level
  (`live.memStrain`), the same verdict the menu bar's RAM dial showed at those moments.

## 2026-11-10 model dots (shipped)
Vinnie: "the dots that show what model is running need to be accurate. they are currently wrongly showing sonnet when
i know those threads are running fable currently". Cause: the model was guessed per folder (the newest transcript in
the folder, the last "model" text in it), so every session sharing a folder got one dot, and a subagent's line could win.
- Now `SessionModels` (Processes.swift) reads each session's own files: `~/.claude/sessions/<pid>.json` (checked
  against when that pid really started) names the session's own transcript, and the model is the latest main-chain
  assistant line in it (no subagent or "<synthetic>" lines). Full rule in DATA.md.
- Never a guess that could be wrong: with no session file, the folder's newest transcript only counts for the one
  session in that folder, and only if written after it started. Otherwise the model is unknown and the dot is gray
  (the session is still listed and counted).
- Cost is flat: rechecked every 20 s, and a transcript that grew is read only from where the last read ended (they
  reach hundreds of MB). `--dump --bench` is the same before and after (33 to 38 ms per tick on a busy Mac).
- Checked 2026-11-10 on the cache build: every running session's dot compared with its own transcript, all match
  (the Fable ones that showed Sonnet now show Fable). Selftest: 17 "sessions:" checks on made-up files in a temp
  folder. Page tests: a session with no model is still counted and drawn gray (window and popover).

## 2026-11-10 review items Vinnie approved (built after the model dots)
- **Heat / low-disk icon, no dot.** The thermometer or drive that takes over from the dials is itself amber, red
  when critical, like a strained dial (`StatusIcon.symbol`). The colors are fixed, so it reads the same on a light
  and a dark menu bar. The item's width is unchanged (the dials' 58 pt picture; 64 pt with the button's padding).
  The icon is still only set when its state changes (`deliver`), and the light/dark observer still only redraws on
  a real flip. Help's two pictures were redrawn (`--render menubar`). Selftest: 6 "icon:" checks (they run last:
  making a real status bar button lets AppKit nap the timers the sampler checks wait on).

- **Icon and pages agree on amber / red.** `StatusIcon.Judge` (with its hysteresis: in at pressure 70, out under
  65, and so on) now runs once per sample inside the sampler and its answer goes out in the snapshot: `strain`
  (memory, swap, cpu, gpu, heat, disk) plus a level per chart point (`live.memStrain`, `long.memStrain` = the
  minute's worst). The menu bar item is drawn from that block (`StatusIcon.State(snapshot:)`) and the pages only
  draw it: app.js no longer has thresholds of its own. So the memory number, the swap number, the chart's line and
  hover, and the 12-hour chart (no more stripes at the line) change color at the same moment as the icon. sample.js
  carries the same fields (it copies the memory rule for its fake data). Nothing else on the pages changed.
  Selftest: 14 "strain:" checks, 2 sampler checks, 1 long-history check. Page tests: 8 new.

- **User column filled for system processes.** Root's, _windowserver's and other users' processes now show their
  owner (`ProcessSampler.owners`: sysctl kern.proc.all, no admin rights, no helper; names cached). Their memory and
  CPU still read "–" (that needs a privileged helper, not built). Because "no user" used to be what kept those rows
  from being quit, the window's `quittable()` now needs the row's user to be the user Vitals runs as (`host.user`
  in the feed); root's, other users', an unknown user's, pid 1 and Vitals itself are never offered. Swift's
  `quitProcess` still checks the uid itself. Selftest: 7 "users:" checks and 1 sampler check. Page tests: 4 new.

- **The 1-hour / 12-hour charts survive a restart.** `LongHistory` saves to
  `~/Library/Application Support/Vitals/history.json` (versioned, written in one step; about 60 KB): at most every
  5 minutes from the sampler, on quit and before sleep (`Sampler.saveState`). Loaded at launch; points 12 hours old
  or more are dropped, and the time Vitals wasn't running is empty minutes, so the charts show a gap, not a line.
  A missing, damaged or other-version file is ignored. The drop-down's 5 minutes stay in memory. Only the installed
  copy started the normal way uses the file (`AppDelegate.historyFile`); test builds, `--selftest` and every other
  option keep history in memory. `kill` / build.sh's pkill now quits Vitals the normal way (a SIGTERM handler calls
  terminate), so an install saves the charts and the "today" baselines too. Selftest: 16 "history:" checks on temp
  files. Page test: a gap in the 12-hour chart is two separate lines.

- **Old files and branches removed.** `design/`, `docs/mockups/` and `BRIEF-mac.md` are out of the repo (nothing
  but the dated log in docs/HISTORY.md mentioned them; they stay in git history up to commit bca07f7). The local
  `renders/` folder was emptied (still gitignored, still where README's `--render` example writes). The merged
  branches are deleted, each proven an ancestor of origin/main first: local fix/audit-efficiency, fix/audit-tidy,
  fix/audit-top4, fix/audit-usability; on GitHub those four plus fix/audit-2026-10-23 and icon/dark. Only `main` is left.

- **Version 1.0.** `Support/Info.plist` says 1.0 with build number 100 (the rule shared with Claude Meter: two
  numbers, build = major × 100 + minor). 1.1 = 101 followed the same day. build.sh no longer stamps the commit count and refuses a
  version / build pair that doesn't fit. About reads the bundle and shows "Version 1.0" (no build number in
  brackets). Tagged `v1.0`. Selftest: 4 "version:" checks.

## 2026-11-10 review (shipped in 2204b93)
Vinnie: "Read this entire project and find everything that's broken, inconsistent, inefficient, or no longer needed.
Fix what you're sure about and list the rest for me to review." Every tracked file was read. Nothing he would see
changes: the pages draw pixel for pixel the same (checked, below).

Fixed:
- **An unknown option can't start a second menu bar copy.** `Flags` (main.swift): any `--option` Vitals doesn't know
  prints the known ones and exits 2. (2026-11-05: `--login-status` on an older build fell through and put two icons
  in the menu bar.) New options must be added to `Flags.known`. Selftest: 3 "flags:" checks.
- **Fan**: when the Mac reports fans but none can be read, the feed says unknown (the fan line is left out) instead
  of 0, which the pages show as "Fan off".
- **Less in every update** (the pages never read these): per-process `idleWakeupsPs` (about 700 rows every 2 s while a
  page shows), `energy.chargerW`, and the plugged-in "time left" estimate (the window shows "To battery" there since
  2026-11-05). `minutesLeft` is now null while plugged in. Selftest: "nothing in the snapshot that no page reads".
- **Unused code out**: `Sampler.latestSnapshot` and its lock, `GPU.utilization`, two unused memory counters; in the
  pages `F.dash`, `F.dgb`, `F.rateZero`, `lastNum`, `Vitals.reveal`, Help's old gauge script, and the CSS for the
  meters, hatches, tiles and status dots the October redesigns removed (app.css 6.8 KB → 5.2 KB).
- **sample.js** (the fake feed a browser gets) no longer carries the 1-hour history, the folder scan or the charger
  total that the real feed dropped in October. build.sh now leaves it out of the app (the app never loads it, and
  fake numbers must never be able to show in the real one).
- **build.sh** stops with an error if a page is missing; the placeholder page from before the pages existed
  (Support/placeholder.html) is gone.
- **`--soak window`** now turns on what the real window turns on (per-process network and the 12-hour charts).
- **Docs**: DATA.md no longer describes the removed 1-hour history, says `quitProcess` sends `started`, lists the
  `started` field, and says a gap is "another user's session", not "screens asleep" (true since 2026-10-31). README's
  layout lists every file. BRIEF-mac.md is marked as an out-of-date record. This file went from a 58 KB log to this
  page; the log is docs/HISTORY.md, unchanged. The second copy of the two menu bar pictures (docs/shots/
  menubar-states-*.png, byte-identical to the ones in Resources/ that Help shows) is gone.
- Stale comments (the resting rule in Sampler, two others).

Checked:
- Pages, in the cloud with headless Chromium: `node scripts/test-pages.js` 17/17 before and after; 14 screenshots
  (window at 5 min / 12 hours with a hover / a row selected / `?gaps` / `?fresh=12`, popover, Help; light and dark)
  are pixel-identical before and after; every CSS color still used is defined and none is left unused.
- Mac (2026-11-10, cache build; committed 2204b93, pushed, installed to /Applications): build 0 warnings, --selftest 108/108 pass, page tests 17/17, renders OK light and dark, unknown flag exits 2.

## Never checked on his real screen
The colored heat icon, the red versions, and a light/dark switch while the colored icon shows (it is only set when
its state changes, but the 2026-10-19 redraw loop only showed in the real bar). The amber drive was showing in
his real (dark) menu bar on 2026-11-10 with normal idle CPU: 0.5 to 0.9% of one core over 30 s.
From older work (details in docs/HISTORY.md): a real light/dark switch with a strained icon showing; the drop-down's
page being released a minute after it closes; a real midnight rollover of the "today" totals; lock/unlock with the
window open (charts show the gap at its real length); the window page's memory after hours open (it crept ~1 MB/min
in a 6 minute off-screen soak).

## Decisions Vinnie already made (don't re-offer)
- Stats only: no headline sentences, verdicts or tips on the pages. Help keeps the explanations.
- The drop-down's rows follow the dials: CPU, GPU, Memory, then Disk, Network, Energy (2026-12-15).
- Menu bar: a picture only, never a number or other changing text, one fixed width (58 pt), three dials. The
  heat / low-disk takeover carries two fixed words ("DISK LOW", "DISK FULL", "MAC HOT"; his pick, 2026-12-14, over
  three other mockups). No battery in the icon or the drop-down (macOS shows it). RAM needle = memory used %.
- Swap is judged by size (45% / 75% of RAM), never by how full the swap files are.
- Sampling stays at 2 s (he declined 5 s), also with the lid shut or the screen locked.
- The drop-down's charts stay at 5 minutes; the longer ranges are in the full window only.
- Vitals opens at login by itself; the menu's Open at Login is the off switch.

## Working rules
- Everything on his Mac runs hidden: no windows, no focus, `open -g`. Test with `--dump`, `--selftest`, `--render`,
  `--soak` and `node scripts/test-pages.js`; ask him for screenshots.
- Commit, push and install need his own typed words. Update README, this file, DATA.md and Help
  (Resources/help.html) with every change, before the commit. All checks green first.
- Versions: two numbers, build = major x 100 + minor (1.2 = 102). Bump `Support/Info.plist` for each release and
  tag it `v1.3`; build.sh refuses a pair that doesn't fit. 1.4 = 104 is installed and tagged `v1.4`; the next version is 1.5 = 105.
- The pages find a row by its id ("r-mem", "ch-mem"), never by its place. Keep it that way: a reorder is then an
  edit to the HTML only.
- A line in the drop-down's right-hand column has 114 px. A new line or number format needs its widest value in
  `fills` / `swaps` in scripts/test-pages.js (the window's go in `heavy()`).
- Test a new option on the cache build (`~/Library/Caches/VitalsBuild/Vitals.app`), never on the installed app.
- After any change to the menu bar icon, measure CPU again in both a light and a dark menu bar (the 2026-10-19 redraw
  loop only showed in the real menu bar).

## Gotchas
- `scripts/build.sh --install` once stopped at its last step with "_LSOpenURLsWithCompletionHandler() failed with
  error -600" (2026-11-10): the new copy was in /Applications but Vitals was NOT running. The script now retries
  and checks that exactly one copy runs; if it still ends with an error, nothing may be running: read the message.
- Running as the user, macOS won't give numbers for root's and other users' processes: memory and CPU show "–" and
  they sort last. Their User column is filled (2026-11-10).
- Ad hoc signing gives every build a new identity, so macOS forgets privacy answers after a rebuild. Vitals asks for
  nothing today. An "Apple Development" identity is in the keychain, but signing with it may pop a password dialog.
- Don't run `memory_pressure -l/-p` (they create real pressure). `nettop` needs `-n`. In zsh `log` is a builtin: use
  `/usr/bin/log`.
- A Mac without a battery has no watts: the Energy charts fall back to the unitless energy score, and the 12-hour
  Energy chart is mostly empty (the score is only read while a page shows).
- `--status-log --status-test` runs a real second copy in the menu bar: quit the installed one first, kill the test
  copy after, relaunch the installed one with `open -g`.
