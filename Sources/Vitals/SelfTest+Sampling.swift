import AppKit
import Foundation

/// `Vitals --selftest`, checks for the sampler and its data (System, Devices, Fan, Processes, Sampler, LongHistory).
/// Called from `SelfTest.run()`; use `check(name, ok, detail)` like the checks in SelfTest.swift.
extension SelfTest {
    static func samplingChecks() {
        reusedRows()
        counterRates()
        samplerClock()
        newerHistory()
    }

    /// With no page showing, a tick carries the rows from the last time they were read, as they were (they're not
    /// built again for nobody); with a page, they're read again.
    private static func reusedRows() {
        let s = Sampler()
        s.setWantProcesses(false)
        let a = s.sampleNow(), b = s.sampleNow()
        func ids(_ snap: [String: Any]) -> [String] { (snap["processes"] as? [[String: Any]] ?? []).compactMap { $0["id"] as? String } }
        func totals(_ snap: [String: Any]) -> [String: Int] { snap["totals"] as? [String: Int] ?? [:] }
        check("rows: with no page, a tick carries the last rows and totals as they were", ids(a).count > 20 && ids(a) == ids(b)
              && !totals(a).isEmpty && totals(a) == totals(b), "\(ids(a).count) rows, then \(ids(b).count)")
        s.setWantProcesses(true)
        Thread.sleep(forTimeInterval: 0.6)
        let c = s.sampleNow()
        let impact = (c["energy"] as? [String: Any])?["impact"]
        check("rows: with a page, they're read again (with rates)", ids(c).count > 20 && impact is NSNumber,
              "\(ids(c).count) rows, impact \(String(describing: impact))")
    }

    /// Rates from counters: per second, and never an absurd number from a counter that started over or wrapped.
    private static func counterRates() {
        check("rates: a counter's rise over 2 s is per second", Sampler.rate(5000, 1000, 2) as? Double == 2000,
              "\(Sampler.rate(5000, 1000, 2))")
        check("rates: a counter that started over (an interface or a drive that came back) is no rate, not a huge one",
              Sampler.rate(10, 5000, 2) is NSNull && Sampler.rate(0, UInt64.max - 5, 2) is NSNull)
        check("rates: no time between readings is no rate", Sampler.rate(10, 5, 0) is NSNull)
        check("cpu: ticks count across the kernel's 32-bit wrap", CPUTicks.delta(5, 0xFFFF_FFF0) == 21 && CPUTicks.delta(300, 100) == 200,
              "\(CPUTicks.delta(5, 0xFFFF_FFF0)), \(CPUTicks.delta(300, 100))")
    }

    /// The clock rates, gaps and "once a minute" go by: seconds, counting time asleep, deaf to date changes.
    private static func samplerClock() {
        let c0 = Sampler.clock()
        Thread.sleep(forTimeInterval: 0.2)
        let step = Sampler.clock() - c0
        check("clock: the sampler's clock runs in seconds", step > 0.15 && step < 1.5, "\(step) s over 0.2 s")
        // Counting time asleep, it stays with the time since boot (a Mac that has slept is hours off if it didn't).
        // The slack allows for the wall clock's own small corrections over a long uptime.
        if let boot = Sysctl.bootTime() {
            let sinceBoot = Date().timeIntervalSince(boot), off = abs(Sampler.clock() - sinceBoot)
            check("clock: the sampler's clock counts time asleep (it keeps up with the time since boot)", off < 60 + sinceBoot / 1000,
                  "clock \(Int(Sampler.clock())) s, since boot \(Int(sinceBoot)) s, awake \(Int(ProcessInfo.processInfo.systemUptime)) s")
        } else {
            check("clock: the sampler's clock counts time asleep (it keeps up with the time since boot)", false, "no kern.boottime")
        }
    }

    /// A history file written by a newer Vitals is never written over (going back a version and forward again keeps
    /// the charts). On made-up files in a temporary folder.
    private static func newerHistory() {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent("vitals-selftest-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: dir) }
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let file = dir.appendingPathComponent("history.json")
        let newer = Data("{\"version\":2,\"series\":{\"cpu\":[1,2,3]}}".utf8)
        try? newer.write(to: file)
        check("history: a newer Vitals's file is recognized", LongHistory.isNewerFormat(at: file))
        let s = Sampler(historyFile: file)
        s.setWantProcesses(false)
        _ = s.sampleNow()
        s.saveState()
        check("history: a file from a newer version is never written over", (try? Data(contentsOf: file)) == newer && s.historyFile == nil)

        var h = LongHistory()
        h.add(["cpu": 1], at: Date())
        _ = h.save(to: file)
        let own = LongHistory.isNewerFormat(at: file)
        try? Data("{\"version\":2,".utf8).write(to: file)
        let cut = LongHistory.isNewerFormat(at: file)
        try? Data("{\"version\":0}".utf8).write(to: file)
        let older = LongHistory.isNewerFormat(at: file)
        try? fm.removeItem(at: file)
        let none = LongHistory.isNewerFormat(at: file)
        check("history: this version's file, a damaged one, an older one or none is not newer", !own && !cut && !older && !none,
              "own \(own), damaged \(cut), older \(older), none \(none)")
    }
}
