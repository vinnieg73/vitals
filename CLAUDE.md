# Vitals

See README.md (what it is, build, test), HANDOFF.md (where things stand now) and DATA.md (the feed the pages get).
docs/HISTORY.md is the dated log of older changes. (The original brief, BRIEF-mac.md, and the first-round mockups in
design/ and docs/mockups/ were removed 2026-11-10; they are in git history up to commit bca07f7.)

## Lessons

### Working on Vinnie's Mac
- A second menu bar launch quits by itself since 1.4 (`AppDelegate.olderCopy`): starting the cache build plainly, or with `--status-log`, while the installed copy runs exits at once (exit 1 for `--status-log`). `--dump`, `--render`, `--soak` and `--selftest` are not menu bar copies and run as before. build.sh --install waits for the old copy to quit before it starts the new one, for the same reason.
- Never open windows on Vinnie's screen to test: use `--dump` and `--render` (borderless window parked at -40000,-40000, activation policy .prohibited).
- Every Mac build, test and install runs in the background (Vinnie, 2026-10-20: "you keep taking control of my computer"): no focus grabs, no foreground launches; relaunch with `open -g` (build.sh does).
- A `--render` of a page takes about 4.5 s on this Mac when the page's "ready" message arrives (first sample, web process start, 1.9 s of fixed waits) and 8 s or more when it doesn't (the 6 s fallback). Time it against the previous build's render, not against a guess.
- Never run `/Applications/Vitals.app/Contents/MacOS/Vitals <flag>` to test a new flag before installing: an older build ignores unknown flags and starts a second menu bar copy (two icons, 2026-11-05). Test flags on the cache build (`~/Library/Caches/VitalsBuild/Vitals.app`), then install. Builds from 2026-11-10 on refuse an option they don't know (`Flags` in main.swift) instead of starting; add a new option to `Flags.known` or it exits with "unknown option".
- `open -g` failed once with error -600 right after the old copy was killed (2026-11-10), leaving the new build installed but not running. build.sh now retries it and ends with an error unless exactly one Vitals runs from /Applications; if an install still ends with an error, read it (nothing may be running).
- Ad hoc signing makes macOS forget privacy answers on every rebuild.

### The menu bar item
- A `variableLength` status item that changes width re-lays out the menu bar and slides icons in and out from behind the notch. Fixed `length`, set once.
- NSStatusItem Preferred Position values on macOS 27 are not screen coordinates and can't be seeded reliably; only autosaveName plus a user ⌘-drag.
- KVO on a status button's `effectiveAppearance` fires again when you set its image: redraw only when the light/dark match really changes, or it loops (~95% of a core, 2026-10-19). An off-screen button doesn't show this; only the real menu bar does.
- Drawing into an `NSBitmapImageRep` at 3x: set `rep.size` (points) BEFORE making the `NSGraphicsContext` from it. Set after, the context works in pixels and the picture lands at a third of the size in one corner; a test that only counts or colors pixels still passes (the selftest's icon check did, until it measured where the ink was, 2026-12-14).
- AppKit puts a text baseline on a whole pixel by itself: moving the dial names' baseline from 19.6 to 19.5 pt changed no pixel at 2x (2026-12-18). To judge an icon tweak, render the strip before and after and count the pixels that differ before looking for a difference.
- An SF Symbol's image has empty room around its drawing, different for each symbol (the drive drew 15 pt wide in a 20 pt box). To size a symbol or set a gap beside it, measure the drawing itself (`StatusIcon.glyphs`), not `image.size`.

### The pages: numbers that must fit
- Never compare an element's `innerHTML` with the string you set: the browser writes it back its own way (`style="width:57.0%"` reads `style="width: 57%;"`), so the compare never matches and the part is rebuilt every 2 s ("Memory by app" was, until 2026-12-18). Remember the string instead: `Vitals.html(el, h)` / `Vitals.text(el, t)` in app.js.
- A preview picture is only as good as its URL: `window.html?range=12h` was ignored by the page until 2026-12-18, so every "12 hours" browser screenshot before then was the 5-minute page. Check that two pictures that should differ do.
- Popover sub-lines must stay short: "Battery 76% · Fan 2,543 rpm" on one line ran into the strip chart. Check the widest values headless before shipping a new line.
- The drop-down's third lines were only ever checked with the sample feed: "Swap 11.19 / 12.00 GB" (swap of 10 GB or more) is 123 px in a column with room for 118, and stuck out over the chart in the installed 1.1 (2026-12-14). A line there has 114 px (128 px column, 10 px padding, 4 px clear of the chart); digits are tabular, so only the digit count matters. A new line or number format in the drop-down needs its widest value added to `fills` / `swaps` in scripts/test-pages.js, and a shorter form (fewer decimals, the same for both numbers of a pair) when it doesn't fit. Never widen the column or shrink the font.
- The window's stats cells and table columns are fixed width, so a number that can grow gets cut off ("17.9  21.1  …" for three two-digit loads, "38.9 MB…" in Net out; 2026-11-10). A new stat or number format needs its widest value added to `heavy()` in scripts/test-pages.js, and a shorter form when it doesn't fit; Chromium and the real web view differ by a pixel or so, so leave 2 px or more.

### The Dock row (2026-12-21)
- Never touch the dock's serial port or AnkerDockManager, or send the dock anything: on this dock one look-alike serial command starts a firmware transfer. Dock.swift reads the IOKit registry, CoreGraphics and one SIOCGIFMEDIA ioctl, and nothing else. It also must not depend on AnkerDockManager or its log (Vinnie quit it; its nettop monitor burned a core).
- A USB device's parent in the IOService plane is the controller's *port* node (`usb-drd0-port-hs`, which names the USB-C port in `UsbIOPort`), not the controller: looking for a parent that "conforms to IOUSBHostController" finds nothing. Climb to the first parent with `UsbIOPort`; the controller is its parent, and the IOUSB plane below the controller holds every device on that USB-C port (the dock's hubs for USB 2 and USB 3 both).
- Compare ports by type AND number (`ParentPortType` + `ParentPortNumber`): MagSafe 1 and USB-C 1 are both "1". The dock sat on Port-USB-C@1, not @3 as first thought; never hard-code a port, a controller or an `enN` name.
- `struct ifmediareq` is 44 bytes on macOS (status at 24, active at 28), so `SIOCGIFMEDIA` is `0xC02C6938`; Swift can't see the macro. No cable reads `autoselect (none)` (valid, not active). Compiled a C check against the SDK header first (2026-12-21).
- A CSS class named `c` is the page's "critical" red (`.c{color:var(--crit)!important}`): the Dock cells were red until the class was renamed. Check the global one-letter classes (`.w`, `.c`) in app.css before naming a new class.
- The unplug path can't be tried on this Mac (nobody can pull the dock from a script): `--fake-dock <none|today|busy|look>` (with `--dump` or `--render`) stands in for it, and the dock-charging path has only been run on made-up data.

### Help
- Help's section ids are an interface: `openHelp(section:)`, `data-section` and `help.html#id` links reach them. Never rename one; scripts/test-help.js fails if one the code asks for is missing.
- Help cuts each menu bar state out of `Resources/menubar-states-{light,dark}.png` by position (80 pt cells at 3x, 2208 x 198 px for 9 states, `.mb` in help.html). Redrawing the strip with other states or sizes means updating `.mb` and the `--i` numbers; scripts/test-help.js checks the picture size (2026-12-18).
- WebKit runs no animation frames (`requestAnimationFrame`) in a window that isn't on screen, so `--render` and `--soak` never run what a page does in one: Help's sidebar following the scroll, the window's rows on scroll and resize. A hidden render can't check those; the Chromium tests do. Never put something a hidden render must show (a first draw, an answer to Swift) behind an animation frame (2026-12-18).
- Help's page scrolls inside `main` (the body doesn't scroll), so a "full page" screenshot, and `--render help`, show only the first screen. To look at all of it headless, set the viewport height to `main.scrollHeight` first.

### macOS facts the sampler depends on
- Time between samples (speeds, gaps, the once-a-minute checks) goes by `Sampler.clock()` (CLOCK_MONOTONIC_RAW: counts time asleep, ignores date changes), never `Date()`. With the date, a clock set forward an hour turned the whole 5-minute chart into a gap, and one set back stopped the free-space and network-interface checks until it caught up. The snapshot's time, "today" and the 12-hour minutes still go by the date.
- Counters can go down (a network adapter or drive that came back under the same name; the kernel's 32-bit per-core CPU ticks wrap). Subtracting with wrap-round gave a speed near 9 billion GB/s that flattened a chart for 5 minutes and went into the saved history. Use `Sampler.rate` (null when the counter went down) and `CPUTicks.delta`.
- `nettop` without `-n` does reverse DNS lookups and takes ~5 s per run; with `-n` it's ~0.03 s.
- Running as the user, `proc_pid_rusage` / `PROC_PIDTASKINFO` fail for root and other users' processes (kernel_task, WindowServer…); Activity Monitor and `top` (setuid root) can see them, Vitals can't.
- The `claude` binary also runs its built-in tools (ugrep) under another argv[0]; tell sessions apart by argv[0], not by the executable path.
- `kern.boottime` moves by a second or so when macOS corrects the clock (often after a wake): never treat an exact boot-time change as a reboot.
- Walking ~/Library/Caches touches Apple Music's caches and makes macOS ask for Media & Apple Music access; skip Apple's caches.
- The "biggest space users" folder scan was removed 2026-10-20 (no page showed it; it cost ~45 s of CPU per launch). Don't bring it back without a page that shows it.
- Node flags can take a separate value (`--conditions node`): when finding the script a runtime runs, take the first argument that looks like a path, not the first non-flag.

### Shell
- In zsh, `log` is a shell builtin: `log show` / `log stream` silently do nothing useful. Use `/usr/bin/log`.
- zsh doesn't split words on `set -- $v` (a loop over "page file mode" strings wrote `docs/shots/.png`): spell each command out, or use bash.
