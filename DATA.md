# Vitals data feed (Swift → pages)

The three pages in Resources/ (window.html, popover.html, help.html) are plain HTML/JS shown in WKWebViews.
Swift samples the Mac every 2 seconds and calls, in every live web view:

    Vitals.update(<snapshot JSON>)

Pages talk back with `window.webkit.messageHandlers.vitals.postMessage({action, ...})`:

| action          | extra fields        | Swift does                                                        |
|-----------------|---------------------|-------------------------------------------------------------------|
| `openWindow`    |                     | show the main window, close the popover                           |
| `openHelp`      | `section?` (string) | show the Help window (optionally `Vitals.scrollTo(section)`)      |
| `quitApp`       |                     | quit Vitals                                                       |
| `quitProcess`   | `pid`, `name`, `started` | page already asked "Quit X?"; send SIGTERM (NSRunningApplication.terminate() for apps), but only if `pid` still started at `started` (the row's own value, handed back) |
| `ready`         |                     | page loaded; push the latest snapshot right away                  |

A message is acted on only from a page's main frame showing a local file (`PageBridge.trusted`); `pid` must be a
whole number that fits a pid (2^32 + 1 is refused, not wrapped to 1).

Opened in a normal browser (no `webkit.messageHandlers`), each page loads `sample.js` and renders the sample snapshot,
so the design can be checked without the app.

## Snapshot

All bytes are raw byte counts (numbers). Memory is shown binary (GiB, labelled "GB", like Activity Monitor);
disk and network decimal (like Finder). Rates are per second. Chart arrays (`live`, `long`) are oldest first.
A rate is null on the first sample (nothing to compare with), across a gap (over 10 s since the last sample), and
when its counter went down (a network interface or a drive that went away and came back starts counting over),
never a wrapped-round absurd number. Time between samples is measured on a clock that counts time asleep and
ignores changes to the date or time, so setting the clock by hand makes no gap and no odd rate.

The feed never rounds for display; the pages do. The window shortens a number that would not fit its cell instead
of cutting it off: sizes read in TB from 1,000 GB; the four totals for today drop the decimal from 100 GB; swap has
two decimals, one from 100 GB; a load average has one decimal, none from 100; in the process table a speed drops
its decimal from 100 MB/s and CPU % / energy from 1,000. A speed of 999.95 MB/s or more reads in GB/s.
The drop-down has 114 px for a line beside a chart (its 128 px column, less 10 px padding and 4 px clear of the
chart), so there a pair of numbers gives up decimals as it grows, the same for both, picked from the bigger one
(`pairDecimals` in popover.html): swap has two decimals while the pair is under 10 GB ("Swap 6.47 / 8.00 GB"),
one from 10 GB ("Swap 11.2 / 12.0 GB"), none from 100 GB ("Swap 116 / 117 GB"); "User 22.4 · Sys 11.1" reads
"User 100 · Sys 0" when either is at 100. A value that would round up to one more digit counts as the next size.
Any field may be `null` when unknown; the page shows "–".
The order of the areas on a page is the page's own: the drop-down and the window show CPU, GPU, Memory, Disk, Network,
Energy (the menu bar dials' order, then the rest), each row found by its name. The order of the keys in the feed means nothing.

```js
{
  time: "2026-10-17T18:17:00-04:00",
  host: { model: "MacBook Pro", chip: "Apple M3 Pro", pCores: 5, eCores: 6, gpuCores: 14,
          memBytes: 19327352832, os: "macOS 26.0", uptimeSec: 706000,
          user: "vinnie" },             // who Vitals runs as: the window offers Quit only for rows with this `user`

  memory: {
    totalBytes, usedBytes,              // used = app + wired + compressed (Activity Monitor "Memory Used")
    appBytes, wiredBytes, compressedBytes, cachedBytes,   // cached = file-backed + purgeable
    freeBytes,                          // total - used - cached, never below 0
    pressurePct,                        // 100 - kern.memorystatus_level (same as `memory_pressure` "free percentage")
    level: "normal" | "warn" | "critical",   // kern.memorystatus_vm_pressure_level 1/2/4
    swapUsedBytes, swapTotalBytes,      // sysctl vm.swapusage
    swapOutBytesSinceBoot               // vm_statistics64 swapouts * page size
  },

  strain: {                             // what is strained (amber) or critical (red): decided once per sample by
    memory, swap, cpu, gpu, heat, disk  // StatusIcon.Judge, each "ok" | "warn" | "crit". The menu bar item draws every
  },                                    // area from it (heat or disk not ok: a thermometer with "MAC HOT" or a drive
                                        // with "DISK LOW" / "DISK FULL" in place of the dials); the pages draw memory and swap (the swap number's color), and
                                        // the popover's "N GB free" (disk.freeBytes) takes disk's color. The
                                        // pages never work it out themselves, so they can't disagree with the icon.
                                        // Lines (in / out, so nothing flickers): memory warn at level warn, pressure
                                        // 70 / 65, or swap max(4 GiB, 45% of RAM) / 1 GiB less; crit at level critical,
                                        // or pressure 85 / 80 with swap 75% of RAM / 1 GiB less. swap: warn at its line,
                                        // crit when memory is crit and swap is at its crit line. cpu, gpu: warn after
                                        // 85%+ for 30 s, until under 75%; after a gap of more than 10 s (sleep, or the
                                        // clock set back) both start again from ok. heat: thermal serious / critical.
                                        // disk: under 10% free (out at 12%) / under 3% (out at 4%); kept as it was
                                        // while free space is unknown.

  cpu: {
    totalPct, userPct, systemPct, idlePct,   // of all cores together; userPct counts nice (low-priority) time too
    cores: [ { kind: "P" | "E", pct } ],     // performance cores first
    load: [1min, 5min, 15min]
  },

  gpu: { pct,                 // IOAccelerator PerformanceStatistics "Device Utilization %"
         rendererPct, tilerPct, // "Renderer Utilization %" (pixels, shading) and "Tiler Utilization %" (shapes, geometry)
         memBytes },            // "In use system memory": the GPU's share of the Mac's RAM in use now

  energy: {
    batteryPct, pluggedIn, charging, fullyCharged, adapterWatts,
    cycles, healthPct,                       // AppleRawMaxCapacity (mAh) / DesignCapacity, at most 100: System
                                             // Settings' "Maximum Capacity" (MaxCapacity is already a % on Apple chips)
                                             // The battery's details and the fan are read while a page shows (and
                                             // at the first sample); with no page the last reading stands.
    minutesLeft,                             // on battery: IOPS time to empty; null while plugged in (the pages show batteryW then)
    thermal: "nominal" | "fair" | "serious" | "critical",   // ProcessInfo.thermalState
    fanRPM,                                  // null if unreadable (page then just omits the fan)
    impact,                                  // sum of the top-level processes' energy right now (unitless score; 100 ≈ one core busy).
                                             // Null while no page shows (process rows are only read then) and on the first sample
    watts,                                   // the whole Mac's draw in W, one decimal: AppleSmartBattery PowerTelemetryData
                                             // SystemLoad (mW), read every tick (one property). Null with no battery
    batteryW                                 // plugged in: what goes into the battery in W (PowerTelemetryData BatteryPower), 0
                                             // when full / held at a limit; null on battery. (The charger's own
                                             // output is watts + batteryW; it isn't sent.)
  },

  // The Dock row. ABSENT (the key is left out) unless the Anker dock (USB 291A:010C, controller A210C) is plugged in; the
  // pages show the row only while it is there. Read while a page shows (and at the first sample); with no page the last
  // reading stands. Plugging and unplugging is an IOKit notification (Dock.swift), not a poll. Everything is read-only
  // (registry, CoreGraphics, one SIOCGIFMEDIA question to the dock's network card); no serial number, MAC address or
  // network name is in it. Any field may be null.
  dock: {
    vendor: "Anker",                         // the dock's USB 3 transport's Manufacturer
    linkGbps: 10,                            // the Mac-to-dock link, IOPortTransportStateUSB3 DataRateDescription ("10 Gbps"); null if USB 3 isn't up
    display: null | {                        // the external display the dock drives; null: none
      name: "KG271U N3",                     // the dock's DisplayPort transport's ProductName ("Display" if it can't be tied to one)
      width: 2560, height: 1440,             // pixels in the current mode
      hz: 144, maxHz: 144,                   // the current refresh rate, and the highest the display offers at this resolution (whole Hz)
      onDock: true                           // proven by the registry (the display's EDID vendor and model match a DisplayPort
                                             // transport on the dock's USB-C port). false: the first external display, shown anyway
    },
    ethernet: null | {                       // the dock's Realtek USB card (0BDA:8153); null: not found
      linkUp: false,                         // SIOCGIFMEDIA says "active"; "autoselect (none)" is a cable that isn't there
      mbps: null, fullDuplex: null,          // the speed and duplex of an up link (10, 100, 1000, 2500...); null while down
      maker: "Realtek"
    },
    power: {
      source: "own" | "dock" | "battery",    // "dock" only when the power source the Mac picked (IOPortFeaturePowerSource with a
                                             // WinningPowerSourceOption) sits on the dock's own port (type and number); "battery":
                                             // not on a charger; otherwise "own" (MagSafe or another port)
      watts                                  // source "dock": that contract's maximum power, whole W; else null
    },
    usb: { devices: 0 }                      // devices under the dock's USB controller that aren't the dock's own 8 chips (4 hubs, the
                                             // network card, its controller, 2 Billboard devices). Never the Mac's other ports
  },

  disk: {
    volume: "Macintosh HD", totalBytes, usedBytes, freeBytes,   // the startup volume, read once a minute. free = available
                                             // for important use, purgeable space included (as Finder counts it); used = total - free
    readBps, writeBps,                       // IOBlockStorageDriver Statistics deltas, internal drives only (disk images skipped)
    readTodayBytes, writtenTodayBytes        // since local midnight (persist the midnight baseline; since boot if unknown)
  },

  network: {
    iface: "Wi-Fi", inBps, outBps, packetsInPs, packetsOutPs,   // the interface with the default route (checked every 10 s);
                                             // null when there's none. Rates are null on the tick the interface changes
    inTodayBytes, outTodayBytes              // since local midnight, same baseline idea, for the interface in use now
  },

  live: {                                    // the strip charts: last 5 minutes, one point every 2 s
    stepSec: 2,                              // up to 150 points each, oldest first; starts with 1 point at launch
                                             // a null point in every series = a gap (Mac asleep, or resting behind another user's session);
                                             // a gap is one null per 2 s away (at most 150), so index = time
    pressurePct: [..], swapUsedBytes: [..],
    memUsedPct: [..],                        // memory.usedBytes / totalBytes × 100, one decimal (Activity Monitor's Memory Used)
    memStrain: [..],                         // strain.memory at that point: 0 ok, 1 warn, 2 crit. Colors the memory chart
    cpuUserPct: [..], cpuSystemPct: [..], gpuPct: [..],
    diskReadBps: [..], diskWriteBps: [..],
    netInBps: [..], netOutBps: [..],
    energyImpact: [..],                      // sum of the top-level processes' energy (same units as Proc.energy)
    powerW: [..]                             // energy.watts. The Energy charts show this when it has numbers, else energyImpact
  },

  long: {                                    // only while the window shows: its 1-hour / 12-hour charts (LongHistory.swift)
    stepSec: 60,                             // one point a minute, up to 720 (12 h), oldest first; the last is the minute in progress
                                             // each point = the average of that minute's non-null samples of that series;
                                             // null = no sample that minute (the Mac asleep). Same keys as live.
                                             // memStrain is the minute's worst level, not an average.
                                             // Sent with one decimal, whole numbers from 100. Minutes are UTC minutes
                                             // since 1970, so time zone and daylight-saving changes don't move them.
                                             // Filled every tick, window or not. The installed app keeps it across
                                             // restarts (LongHistory: ~/Library/Application Support/Vitals/history.json,
                                             // {version: 1, lastMinute, keys, rows}, written whole to a temporary file
                                             // and renamed); the time it wasn't running is nulls. A damaged or
                                             // too-old file is ignored and written over; one with a newer version is
                                             // never written over (that copy keeps its charts in memory only).
    pressurePct: [..], memUsedPct: [..], memStrain: [..], swapUsedBytes: [..], cpuUserPct: [..], cpuSystemPct: [..], gpuPct: [..],
    diskReadBps: [..], diskWriteBps: [..], netInBps: [..], netOutBps: [..], energyImpact: [..], powerW: [..]
  },

  totals: { processes, threads },            // processes: every pid, root's included; threads: of the processes Vitals can read.
                                             // totals and processes are read while a page shows; with no page, each
                                             // snapshot carries the last ones read, unchanged

  processes: [ Proc ]   // top level rows; Swift does the grouping
}

Proc = {
  id,                  // stable string: "pid:123", or for an app with helpers "group:<name slug>" ("group:claude",
                       // "group:safari"; a second copy gets "-2"), or "group:claude-code"
  pid,                 // null for a synthetic group
  name,
  kind: "app" | "process" | "group" | "session",   // an app with helpers stays "app" (its id is "group:…");
                                                   // "group" is only the synthetic Claude Code row
  user,                // "vinnie", "root", "_windowserver": the effective user, for every process (root's and other
                       // users' come from sysctl kern.proc.all, which needs no rights; their numbers below stay null)
  memBytes,            // phys_footprint (what Activity Monitor's Memory column shows); groups = sum
  cpuPct, cpuTimeSec, threads,
  energy,              // Activity Monitor-style energy impact: cpuPct + 0.02 × wakeups per second (groups = sum)
  diskReadBps, diskWriteBps, netInBps, netOutBps,
                       // cpuPct, energy and the disk rates run from the last time rows were read: null the first time
                       // (and for root's / other users' processes), 0 for a process that started since. netInBps /
                       // netOutBps come from `nettop` every 10 s while the window shows: null otherwise, 0 for a
                       // process nettop didn't list
  model,               // sessions only: "Opus" | "Sonnet" | "Haiku" | "Fable" | null (not known: the pages draw a gray dot)
  note,                // optional short gray words from Swift (e.g. "virtual machine", "runs on node"); the page also has its own table
  started,             // when the process started (mach ticks, as a string so the page hands it back exactly with
                       // quitProcess); null for a synthetic group and for root's / other users' processes
  startedBy,           // top-level loose processes only: "Claude Code · <session folder>" or the app that started it (parent
                       // chain, 12 hops), else null. A node / python3 / ruby / bun / deno row is named after its script.
  children: [ Proc ]   // helpers under their app; Claude Code sessions under group:claude-code
}
```

Grouping wanted: an app's helper processes under the app (by responsible pid / bundle path). The Claude desktop app
gets its virtualization VM process as a child named "Sandbox virtual machine". Every `claude` CLI process becomes a
`session` child of one synthetic "Claude Code" group, named by its working folder's last path component.

`model` is that session's own, never a guess from a folder it shares (`SessionModels` in Processes.swift). Each live
session keeps `~/.claude/sessions/<pid>.json` (`pid`, `sessionId`, `cwd`, `procStart`); the file only counts if
`procStart` is when that pid really started (a pid gets reused). Its transcript is
`~/.claude/projects/<cwd with every non-letter/digit as "-">/<sessionId>.jsonl`, and the model is the latest line there
with `type` "assistant", `isSidechain` not true (a subagent's doesn't count) and a `message.model` that isn't
"<synthetic>": claude-opus-* → Opus, claude-sonnet-* → Sonnet, claude-haiku-* → Haiku, claude-fable-* → Fable, anything
else null. So a switch of model shows with the session's next answer, and a resumed session reads the transcript its
file names. With no session file of its own (or no transcript yet), the folder's newest transcript is used only if
this is the one session in that folder and the transcript was written after the session started; otherwise `model`
is null. Rechecked every 20 s; a transcript that grew is read only from where the last read ended.
