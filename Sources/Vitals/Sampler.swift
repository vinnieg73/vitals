import Darwin
import Foundation

/// Builds the DATA.md snapshot every 2 seconds on a background queue.
final class Sampler: @unchecked Sendable {
    let host = HostInfo.read()
    let processes = ProcessSampler()
    private let daily = DailyBaseline()
    private let queue = DispatchQueue(label: "vitals.sampler", qos: .utility)
    private var timer: DispatchSourceTimer?   // queue only
    private var resting = false     // queue only

    // Previous counters, for rates.
    private var prevTicks: [[UInt64]] = []
    private var prevDisk: (read: UInt64, written: UInt64)?
    private var prevNet: Network.Counters?
    private var prevNetIface: String?
    /// When the last full sample was taken, in `Sampler.clock()` seconds (not the date: see there).
    private var prevAt: Double?

    // The strip charts: every sample, the last 5 minutes (DATA.md `live`).
    private static let liveLength = 150
    private var live: [String: [Any]] = [:]
    // The window's long charts: one point a minute, 12 hours (LongHistory). Filled every tick; sent only while the
    // window shows, since the popover doesn't draw it.
    private var longHist = LongHistory()
    private var wantLong = false   // queue only
    /// Where the long charts are kept across restarts, or nil (every test and command-line mode: in memory only).
    let historyFile: URL?
    static let historySaveEvery: TimeInterval = 300
    private var historySavedAt = Date()   // queue only

    private var iface: (bsd: String, name: String)?
    private var ifaceCheckedAt = -Double.infinity   // `Sampler.clock()` seconds
    // Free space asks CacheDelete for purgeable space, which is slow-ish: once a minute is plenty.
    private var vol: (name: String?, total: UInt64?, free: UInt64?) = (nil, nil, nil)
    private var volCheckedAt = -Double.infinity     // `Sampler.clock()` seconds
    // Battery and fan only show in the window and popover: read while a page shows, else keep the last reading.
    private var power: Power.Reading?
    private var fanRPM: Any = NSNull()
    /// The Dock row's numbers (DATA.md `dock`), nil with no dock. Like the battery and the fan they are only read while
    /// a page shows (and on the first sample); the menu bar alone keeps the last reading. The dock coming and going
    /// is an event (Dock.swift), so with no page nothing here reads anything.
    private var dockJSON: [String: Any]?
    private var dockRead = false

    // What is strained or critical, decided once per sample for the menu bar item and the pages alike (`strain`).
    private let judge = StatusIcon.Judge()   // queue only

    private var latest: [String: Any]?   // queue only: the last snapshot delivered
    var onSnapshot: (([String: Any]) -> Void)?

    /// A page is showing. Process rows (and battery / fan) are only sampled then; with just the menu bar, only
    /// what the dials and the charts' history need.
    private var wantProcesses = true
    /// The process rows as the pages get them, and their totals: made once each time the rows are sampled. With no
    /// page showing, every tick reuses them as they are instead of building ~1,500 rows again for nobody.
    private var lastRows: (json: [[String: Any]], totals: [String: Any])?
    private var lastForPage = false   // queue only: the last sample was taken while a page showed (fresh rows)

    /// `historyFile`: only the installed menu bar app passes one (`AppDelegate.historyFile`). What it holds is
    /// loaded now; it's written back at most every 5 minutes and by `saveState()` (quit, before sleep).
    /// A file a newer Vitals wrote (a later format) is left as it is: this copy keeps its charts in memory only,
    /// so going back a version and forward again loses nothing.
    init(historyFile: URL? = nil) {
        let file = historyFile.flatMap { LongHistory.isNewerFormat(at: $0) ? nil : $0 }
        self.historyFile = file
        if let file, let kept = LongHistory.load(from: file) { longHist = kept }
    }

    func start() {
        // On the queue, so the timer and the settings it's scheduled from are only ever touched there.
        queue.async { [weak self] in
            guard let self else { return }
            let t = DispatchSource.makeTimerSource(queue: self.queue)
            t.setEventHandler { [weak self] in self?.sampleIfDue() }
            self.timer = t
            self.reschedule(now: true)
            t.resume()
        }
    }

    func setWantNetwork(_ on: Bool) { queue.async { self.processes.wantNetwork = on } }
    func setWindowOpen(_ on: Bool) { setWantNetwork(on); queue.async { self.wantLong = on } }
    func setWantProcesses(_ on: Bool) {
        queue.async {
            guard on != self.wantProcesses else { return }
            self.wantProcesses = on
            self.reschedule(now: false)
        }
    }
    /// One extra sample right away, delivered like a timer tick (unless one just ran, see `sampleIfDue`).
    func kick() {
        queue.async { self.sampleIfDue() }
    }

    /// A sample, delivered. Not a full one under half a second after the last (an unlock with the window open asks
    /// twice, the end of the rest and the window coming back, in either order): that would measure CPU, disk and
    /// network over a few ms, a spike that flattens a chart's scale for 5 minutes. Then the last snapshot stands, and
    /// if it was taken without a page (stale process rows) and a page now wants them, it gets fresh rows only.
    private func sampleIfDue() {
        let ago = prevAt.map { Self.clock() - $0 }
        if let ago, ago >= 0, ago < 0.5 {
            guard wantProcesses && !lastForPage, let snap = latest else { return }
            let s = withFreshRows(snap)
            latest = s
            onSnapshot?(s)
            return
        }
        let s = sample()
        latest = s
        onSnapshot?(s)
    }

    /// `snap` with process rows (and energy impact) sampled now. Their rates run from the last time rows were
    /// sampled, not over the last few ms.
    private func withFreshRows(_ snap: [String: Any]) -> [String: Any] {
        let procs = processes.sample()
        let rows = Self.pageRows(procs)
        lastRows = rows
        lastForPage = true
        var out = snap
        out["processes"] = rows.json
        out["totals"] = rows.totals
        // The battery and fan too: the snapshot's were read when a page last showed, maybe hours ago.
        out["energy"] = energySection(fresh: true, impact: num(procs.rows.reduce(0) { $0 + ($1.energy ?? 0) }, 1))
        if let dock = dockSection(fresh: true) { out["dock"] = dock } else { out.removeValue(forKey: "dock") }
        if wantLong { out["long"] = longHist.json() }
        return out
    }

    /// The energy block. The battery's details and the fan are read when `fresh` (a page shows, or the first sample);
    /// the watts (the Mac's own, and what goes into the battery) every time (one property), so the Energy chart is full
    /// when a page opens, like the others.
    private func energySection(fresh: Bool, impact: Any) -> [String: Any] {
        if fresh || power == nil {
            power = Power.read()
            if let rpm = Fan.rpm(), rpm.isFinite, rpm < 100_000 { fanRPM = Int(rpm.rounded()) } else { fanRPM = NSNull() }
        }
        let p = power ?? Power.Reading(), tele = Power.telemetry()
        return [
            "batteryPct": p.batteryPct ?? NSNull(), "pluggedIn": p.pluggedIn ?? NSNull(),
            "charging": p.charging ?? NSNull(), "fullyCharged": p.fullyCharged ?? NSNull(),
            "adapterWatts": p.adapterWatts ?? NSNull(), "cycles": p.cycles ?? NSNull(),
            "healthPct": p.healthPct ?? NSNull(), "minutesLeft": p.minutesLeft ?? NSNull(),
            "thermal": Power.thermal(), "fanRPM": fanRPM,
            "impact": impact, "watts": num(tele.load, 1),
            // plugged in: what goes into the battery (0 once it's full or held at a limit); null on battery
            "batteryW": p.pluggedIn == true && tele.load != nil ? num(tele.toBattery ?? 0, 1) : NSNull(),
        ]
    }
    /// The `dock` object, or nil (the key is then left out of the snapshot). Read when `fresh` and on the first sample.
    private func dockSection(fresh: Bool) -> [String: Any]? {
        if fresh || !dockRead {
            dockRead = true
            dockJSON = Dock.shared.section(pluggedIn: power?.pluggedIn)
        }
        return dockJSON
    }

    /// Quit, or the Mac about to sleep: the "today" baselines and the long charts go to disk now.
    func saveState() {
        queue.sync {
            daily.save()
            saveHistory(at: Date())
        }
    }

    private func saveHistory(at now: Date) {
        guard let historyFile else { return }
        historySavedAt = now
        longHist.save(to: historyFile)
    }

    /// Resting: one sample a minute (enough for the midnight baseline and the strain levels) instead of every 2 s.
    /// Only another user's session in front rests (`AppDelegate.slowsSampling`); screens asleep or locked keep 2 s
    /// since 2026-10-31. Ending the rest takes a fresh sample at once and goes back to every 2 s.
    func setResting(_ on: Bool) {
        queue.async {
            guard on != self.resting else { return }
            self.resting = on
            self.reschedule(now: !on)
        }
    }

    /// Every 2 s, or once a minute while resting. The slack lets macOS fold the wakeup in with others: a
    /// second with only the menu bar showing, 0.2 s while a page shows (its charts step every 2 s).
    private func reschedule(now: Bool) {
        guard let t = timer else { return }
        let every: Double = resting ? 60 : 2
        let leeway: DispatchTimeInterval = resting ? .seconds(5) : wantProcesses ? .milliseconds(200) : .seconds(1)
        t.schedule(deadline: .now() + (now ? 0 : every), repeating: every, leeway: leeway)
    }

    /// Takes one sample synchronously (used by --dump; call twice for real rates).
    func sampleNow() -> [String: Any] { queue.sync { let s = sample(); latest = s; return s } }

    // MARK: -

    private func sample() -> [String: Any] {
        let now = Date(), at = Self.clock()
        let dt = prevAt.map { at - $0 } ?? 0
        prevAt = at
        // More than 10 s since the last sample (the Mac slept, or Vitals was resting at one sample a minute):
        // no disk / network rates across it, and a gap in the 5-minute charts rather than a fake dip.
        let gap = dt > 10

        let memory = memorySection()
        let cpu = cpuSection()
        let gpu = GPU.stats(), gpuPct = gpu.pct
        let rows: (json: [[String: Any]], totals: [String: Any])
        // Energy impact needs the process rows, which are only sampled while a page shows; null otherwise
        // (and on the first sample, which has no rates yet).
        var impact: Any = NSNull()
        lastForPage = wantProcesses
        if wantProcesses || lastRows == nil {
            let procs = processes.sample()
            rows = Self.pageRows(procs)
            lastRows = rows
            if dt > 0 { impact = num(procs.rows.reduce(0) { $0 + ($1.energy ?? 0) }, 1) }
        } else {
            rows = lastRows!
        }

        // Disk
        if at - volCheckedAt >= 60 {
            vol = Disk.volume()
            volCheckedAt = at
            // Foundation caches the system time zone; once a minute, look again (travel, or a change in Settings),
            // so "today" rolls over at the right midnight.
            NSTimeZone.resetSystemTimeZone()
        }
        let diskNow = Disk.counters()
        var readBps: Any = NSNull(), writeBps: Any = NSNull()
        if let d = diskNow, let p = prevDisk, dt > 0, !gap {
            readBps = Self.rate(d.read, p.read, dt)
            writeBps = Self.rate(d.written, p.written, dt)
        }
        prevDisk = diskNow

        // Network (primary interface, re-checked every 10 s)
        if at - ifaceCheckedAt > 10 {
            ifaceCheckedAt = at
            if let bsd = Network.primaryInterface() {
                // The display name ("Wi-Fi") asks SystemConfiguration for every interface: only when it changes.
                if bsd != iface?.bsd { iface = (bsd, Network.displayName(bsd: bsd) ?? bsd) }
            } else { iface = nil }
        }
        let netNow = iface.flatMap { Network.counters(bsd: $0.bsd) }
        var net: [String: Any] = ["iface": iface?.name ?? NSNull(), "inBps": NSNull(), "outBps": NSNull(),
                                  "packetsInPs": NSNull(), "packetsOutPs": NSNull()]
        if let n = netNow, let p = prevNet, prevNetIface == iface?.bsd, dt > 0, !gap {
            net["inBps"] = Self.rate(n.inBytes, p.inBytes, dt)
            net["outBps"] = Self.rate(n.outBytes, p.outBytes, dt)
            net["packetsInPs"] = Self.rate(n.inPackets, p.inPackets, dt)
            net["packetsOutPs"] = Self.rate(n.outPackets, p.outPackets, dt)
        }
        prevNet = netNow
        prevNetIface = iface?.bsd

        var counters: [String: UInt64] = [:]
        if let d = diskNow { counters["diskR"] = d.read; counters["diskW"] = d.written }
        if let n = netNow, let bsd = iface?.bsd { counters["netI." + bsd] = n.inBytes; counters["netO." + bsd] = n.outBytes }
        let today = daily.today(counters)
        net["inTodayBytes"] = iface.flatMap { today["netI." + $0.bsd] } ?? NSNull()
        net["outTodayBytes"] = iface.flatMap { today["netO." + $0.bsd] } ?? NSNull()

        let used: Any = (vol.total != nil && vol.free != nil) ? vol.total! - min(vol.total!, vol.free!) : NSNull()
        let disk: [String: Any] = [
            "volume": vol.name ?? NSNull(), "totalBytes": vol.total ?? NSNull(), "usedBytes": used,
            "freeBytes": vol.free ?? NSNull(), "readBps": readBps, "writeBps": writeBps,
            "readTodayBytes": today["diskR"] ?? NSNull(), "writtenTodayBytes": today["diskW"] ?? NSNull(),
        ]

        let energy = energySection(fresh: wantProcesses, impact: impact)
        // The verdict (with the menu bar item's hysteresis), from the same numbers this snapshot carries.
        let memStrain = judge.state(from: ["memory": memory, "cpu": cpu, "gpu": ["pct": num(gpuPct, 0)], "energy": energy, "disk": disk], now: now)
            .level(.memory).rawValue
        let strain = judge.block

        // Memory Used (app + wired + compressed, as Activity Monitor) as a % of RAM, one decimal.
        let memUsedPct: Any = {
            guard let used = (memory["usedBytes"] as? NSNumber)?.doubleValue,
                  let total = (memory["totalBytes"] as? NSNumber)?.doubleValue, total > 0 else { return NSNull() }
            return (used / total * 1000).rounded() / 10
        }()
        let point: [String: Any] = [
            "pressurePct": memory["pressurePct"] ?? NSNull(), "memUsedPct": memUsedPct, "memStrain": memStrain,
            "swapUsedBytes": memory["swapUsedBytes"] ?? NSNull(),
            "cpuUserPct": cpu["userPct"] ?? NSNull(), "cpuSystemPct": cpu["systemPct"] ?? NSNull(),
            "gpuPct": num(gpuPct, 0), "diskReadBps": readBps, "diskWriteBps": writeBps,
            "netInBps": net["inBps"] ?? NSNull(), "netOutBps": net["outBps"] ?? NSNull(), "energyImpact": impact,
            "powerW": energy["watts"] ?? NSNull(),
        ]
        if gap {
            // The charts place points by index, one slot per 2 s: fill the time away with empty slots so what came
            // before slides back to where it really was (or off the 5 minutes), instead of sitting next to "now".
            let empty = point.mapValues { _ -> Any in NSNull() }
            for _ in 0..<Self.gapSlots(dt) { addLive(empty) }
        } else {
            addLive(point)
        }
        var liveOut: [String: Any] = live
        liveOut["stepSec"] = 2
        longHist.add(point, at: now)
        // To disk at most every 5 minutes (a clock set back counts as due), so a crash loses little of the charts.
        if historyFile != nil, now.timeIntervalSince(historySavedAt) >= Self.historySaveEvery || now < historySavedAt { saveHistory(at: now) }

        let uptime = Sysctl.bootTime().map { Int(now.timeIntervalSince($0)) }
        let hostOut: [String: Any] = [
            "model": host.model ?? NSNull(), "chip": host.chip ?? NSNull(), "pCores": host.pCores ?? NSNull(),
            "eCores": host.eCores ?? NSNull(), "gpuCores": host.gpuCores ?? NSNull(), "memBytes": host.memBytes,
            "os": host.os, "uptimeSec": uptime ?? NSNull(), "user": Self.userName,
        ]

        var out: [String: Any] = [
            "time": Self.timeString(now),
            "host": hostOut,
            "memory": memory,
            "cpu": cpu,
            "gpu": ["pct": num(gpuPct, 0), "rendererPct": num(gpu.rendererPct, 0), "tilerPct": num(gpu.tilerPct, 0),
                    "memBytes": gpu.memBytes.map { $0 as Any } ?? NSNull()],
            "energy": energy,
            "disk": disk,
            "network": net,
            "strain": strain,
            "live": liveOut,
            "totals": rows.totals,
            "processes": rows.json,
        ]
        if wantLong { out["long"] = longHist.json() }
        if let dock = dockSection(fresh: wantProcesses) { out["dock"] = dock }
        return out
    }

    /// The rows and their totals as the snapshot carries them.
    private static func pageRows(_ p: ProcessSampler.Result) -> (json: [[String: Any]], totals: [String: Any]) {
        (p.rows.map { $0.json() }, ["processes": p.processes, "threads": p.threads])
    }

    /// Seconds on a clock that keeps counting while the Mac sleeps and never jumps when the date or time is changed
    /// (by hand, or macOS correcting it). Rates, gaps and "once a minute" go by this; the snapshot's time, "today"
    /// and the long charts' minutes go by the date. CLOCK_MONOTONIC_RAW is mach_continuous_time: it counts time
    /// asleep (CLOCK_UPTIME_RAW doesn't) and, unlike CLOCK_MONOTONIC, isn't nudged when macOS corrects the clock.
    static func clock() -> Double { Double(clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW)) / 1e9 }

    /// Per second from two readings of a counter `dt` seconds apart. Null when it went down: a counter that started
    /// over (a network interface or a drive that went away and came back) would otherwise wrap round to an absurd
    /// rate that flattens a chart's scale for 5 minutes and lands in the 12-hour history.
    static func rate(_ now: UInt64, _ before: UInt64, _ dt: Double) -> Any {
        guard now >= before, dt > 0 else { return NSNull() }
        return num(Double(now - before) / dt, 0)
    }

    /// Who Vitals runs as: the only user whose processes the pages offer to quit.
    static let userName = NSUserName()

    private static let timeFormatter: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.timeZone = .current
        f.formatOptions = [.withInternetDateTime]
        return f
    }()

    /// The snapshot time with the current time zone's offset (followed if the Mac changes zones).
    static func timeString(_ date: Date, zone: TimeZone = .current) -> String {
        if timeFormatter.timeZone?.identifier != zone.identifier { timeFormatter.timeZone = zone }
        return timeFormatter.string(from: date)
    }

    // MARK: memory

    private func memorySection() -> [String: Any] {
        let total = host.memBytes
        var out: [String: Any] = ["totalBytes": total]
        let page = Mach.pageSize
        if let vm = VMCounters.read() {
            // Activity Monitor's split: App = anonymous memory not marked purgeable, Cached = file-backed + purgeable.
            let app = (vm.internalPages &- min(vm.internalPages, vm.purgeablePages)) * page
            let wired = vm.wiredPages * page
            let compressed = vm.compressorPages * page
            let cached = (vm.externalPages + vm.purgeablePages) * page
            let used = app + wired + compressed
            out["appBytes"] = app
            out["wiredBytes"] = wired
            out["compressedBytes"] = compressed
            out["cachedBytes"] = cached
            out["usedBytes"] = used
            out["freeBytes"] = total > used + cached ? total - used - cached : 0
            out["swapOutBytesSinceBoot"] = vm.swapouts * page
        } else {
            for k in ["appBytes", "wiredBytes", "compressedBytes", "cachedBytes", "usedBytes", "freeBytes", "swapOutBytesSinceBoot"] {
                out[k] = NSNull()
            }
        }
        if let level = Sysctl.number("kern.memorystatus_level") {
            out["pressurePct"] = Double(100 - level)
        } else { out["pressurePct"] = NSNull() }
        switch Sysctl.number("kern.memorystatus_vm_pressure_level") {
        case 4?: out["level"] = "critical"
        case 2?: out["level"] = "warn"
        case 1?: out["level"] = "normal"
        default: out["level"] = NSNull()
        }
        if let s = Sysctl.swap() {
            out["swapUsedBytes"] = s.used
            out["swapTotalBytes"] = s.total
        } else { out["swapUsedBytes"] = NSNull(); out["swapTotalBytes"] = NSNull() }
        return out
    }

    // MARK: cpu

    private func cpuSection() -> [String: Any] {
        let ticks = CPUTicks.read()
        defer { prevTicks = ticks }
        var load = [Double](repeating: 0, count: 3)
        let loadOK = getloadavg(&load, 3) == 3
        var out: [String: Any] = ["load": loadOK ? load.map { num($0, 2) } : NSNull()]
        guard ticks.count == prevTicks.count, !ticks.isEmpty else {
            for k in ["totalPct", "userPct", "systemPct", "idlePct"] { out[k] = NSNull() }
            out["cores"] = host.coreKinds.sorted { $0 == "P" && $1 == "E" }.map { ["kind": $0, "pct": NSNull()] }
            return out
        }
        var user: UInt64 = 0, sys: UInt64 = 0, idle: UInt64 = 0
        var cores: [(kind: String, pct: Double)] = []
        for (i, t) in ticks.enumerated() {
            let p = prevTicks[i]
            func ticks(_ state: Int) -> UInt64 { CPUTicks.delta(t[state], p[state]) }
            let u = ticks(Int(CPU_STATE_USER)) + ticks(Int(CPU_STATE_NICE))
            let s = ticks(Int(CPU_STATE_SYSTEM))
            let id = ticks(Int(CPU_STATE_IDLE))
            user += u; sys += s; idle += id
            let all = u + s + id
            let kind = i < host.coreKinds.count ? host.coreKinds[i] : "E"
            cores.append((kind, all > 0 ? Double(u + s) / Double(all) * 100 : 0))
        }
        let all = Double(user + sys + idle)
        if all > 0 {
            out["userPct"] = num(Double(user) / all * 100, 1)
            out["systemPct"] = num(Double(sys) / all * 100, 1)
            out["idlePct"] = num(Double(idle) / all * 100, 1)
            out["totalPct"] = (Double(user + sys) / all * 1000).rounded() / 10
        } else {
            for k in ["totalPct", "userPct", "systemPct", "idlePct"] { out[k] = NSNull() }
        }
        // Performance cores first, each group in logical-cpu order.
        let ordered = cores.filter { $0.kind == "P" } + cores.filter { $0.kind != "P" }
        out["cores"] = ordered.map { ["kind": $0.kind, "pct": num($0.pct, 0)] as [String: Any] }
        return out
    }

    // MARK: live

    /// How many empty 2 s chart slots stand for `dt` seconds away (the last one is this sample's own, empty point):
    /// none for a normal tick, at most a full chart.
    static func gapSlots(_ dt: Double) -> Int {
        guard dt > 10 else { return 0 }
        return Int(min(Double(liveLength), (dt / 2).rounded()))   // dt can be huge after a clock change: clamp before Int
    }

    private func addLive(_ point: [String: Any]) {
        for (k, v) in point {
            var a = live[k] ?? []
            a.append(v)
            if a.count > Self.liveLength { a.removeFirst(a.count - Self.liveLength) }
            live[k] = a
        }
    }

}
