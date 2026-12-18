import AppKit
import Foundation

/// `Vitals --selftest`, checks for the sampler and its data (System, Devices, Fan, Processes, Sampler, LongHistory).
/// Called from `SelfTest.run()`; use `check(name, ok, detail)` like the checks in SelfTest.swift.
extension SelfTest {
    static func samplingChecks() {
        reusedRows()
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
}
