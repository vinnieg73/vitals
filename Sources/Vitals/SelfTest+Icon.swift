import AppKit
import Foundation

/// `Vitals --selftest`, checks for the menu bar item (StatusIcon, MenuBarPreview).
/// Called from `SelfTest.run()`; use `check(name, ok, detail)` like the checks in SelfTest.swift.
extension SelfTest {
    static func iconChecks() {
        judgeEdges()
        takeoverRedraws()
        tooltips()
        evenInk()
    }

    /// `img` drawn into a bitmap at 3x, the picture filling it (rows top to bottom, like the picture's y).
    private static func pixels(_ img: NSImage) -> NSBitmapImageRep? {
        let w = Int(img.size.width) * 3, h = Int(img.size.height) * 3
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: w, pixelsHigh: h, bitsPerSample: 8, samplesPerPixel: 4,
                                         hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)
        else { return nil }
        rep.size = img.size   // in points, before the context is made from it
        guard let context = NSGraphicsContext(bitmapImageRep: rep) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        img.draw(in: NSRect(origin: .zero, size: img.size))
        NSGraphicsContext.restoreGraphicsState()
        return rep
    }

    /// Beside a strained dial the others are drawn in the see-through `labelColor`: one even tone, with no darker
    /// spot where the needle crosses the hub (the calm, template dials never had one).
    private static func evenInk() {
        let state = StatusIcon.State(cpu: 50, gpu: 10, ram: 94, levels: [.memory: .warn])   // CPU needle straight up
        for name in [NSAppearance.Name.aqua, .darkAqua] {
            guard let look = NSAppearance(named: name), let rep = pixels(StatusIcon.dials(state, appearance: look)) else {
                check("icon: the gray dials beside a strained one draw (\(name.rawValue))", false, "couldn't draw")
                continue
            }
            let arc = rep.colorAt(x: 27, y: 12)?.alphaComponent ?? 0   // the CPU dial's arc at its top: (9, 4.0) pt
            let hub = rep.colorAt(x: 27, y: 32)?.alphaComponent ?? 0   // its hub, under the needle: (9, 10.9) pt
            check("icon: a gray dial beside a strained one is one even tone, no darker blot at the hub (\(name.rawValue))",
                  arc > 0.5 && abs(hub - arc) < 0.04, String(format: "arc %.2f, hub %.2f", arc, hub))
        }
    }

    /// The tooltip (also VoiceOver's label) for every state, in plain words: what the picture shows comes first.
    private static func tooltips() {
        let want = [
            "Vitals: CPU 38%, GPU 10%, memory 80% used",
            "Vitals: CPU 0%, GPU 0%, memory 0% used",
            "Vitals: CPU 100%, GPU 100%, memory 100% used",
            "Vitals: CPU 40%, GPU 12%, memory 94% used — memory strained",
            "Vitals: CPU 40%, GPU 12%, memory 96% used — memory critical",
            "Vitals: CPU 92%, GPU 30%, memory 80% used — CPU strained",
            "Vitals: CPU 45%, GPU 91%, memory 80% used — GPU strained",
            "Vitals: CPU 92%, GPU 30%, memory 96% used — CPU strained, memory critical",
            "Vitals: CPU 38%, GPU 10%, memory 80% used — Mac hot",
            "Vitals: CPU 38%, GPU 10%, memory 80% used — Mac overheating",
            "Vitals: CPU 38%, GPU 10%, memory 80% used — disk space low",
            "Vitals: CPU 38%, GPU 10%, memory 80% used — disk almost full",
        ]
        let got = StatusIcon.allStates.map(StatusIcon.tooltip)
        check("icon: every state's tooltip says what's wrong in plain words", got == want,
              "\(zip(got, want).filter { $0.0 != $0.1 }.map { $0.0 })")
        let both = StatusIcon.tooltip(StatusIcon.State(cpu: 92, gpu: 10, ram: 96, levels: [.memory: .critical, .heat: .warn, .disk: .critical, .cpu: .warn]))
        check("icon: with heat and disk both, the one showing is named first, then the other, then the dials left to right",
              both.hasSuffix(" — disk almost full, Mac hot, CPU strained, memory critical"), both)
    }

    /// A takeover picture never changes while it shows, so needles moving behind it don't hand the menu bar a new
    /// image: only the tooltip follows them.
    private static func takeoverRedraws() {
        let button = NSStatusBarButton(frame: NSRect(x: 0, y: 0, width: 100, height: 24))
        StatusIcon.apply(StatusIcon.State(cpu: 38, gpu: 10, ram: 80, levels: [.disk: .warn]), to: button)
        let first = button.image, firstTip = button.toolTip
        StatusIcon.apply(StatusIcon.State(cpu: 70, gpu: 40, ram: 85, levels: [.disk: .warn]), to: button)
        check("icon: while DISK LOW shows, moving needles keep the same picture and change only the tooltip",
              first != nil && button.image === first && button.toolTip != firstTip && button.toolTip?.contains("CPU 70%") == true,
              "same picture \(button.image === first), tooltip \(button.toolTip ?? "nil")")
        StatusIcon.apply(StatusIcon.State(cpu: 70, gpu: 40, ram: 85, levels: [.disk: .critical]), to: button)
        let full = button.image
        StatusIcon.apply(StatusIcon.State(cpu: 70, gpu: 40, ram: 85), to: button)
        let dials = button.image
        StatusIcon.apply(StatusIcon.State(cpu: 70, gpu: 40, ram: 85, levels: [.disk: .warn]), to: button)
        check("icon: DISK FULL, the dials and DISK LOW again each get their own picture",
              full !== first && dials !== full && dials !== first && button.image === first && button.image?.isTemplate == false && dials?.isTemplate == true)
    }

    /// The judge's verdicts at the edges: across a sleep, with the clock set back, with numbers missing or not
    /// numbers at all, and which takeover wins.
    private static func judgeEdges() {
        typealias Area = StatusIcon.Area
        typealias Severity = StatusIcon.Severity
        let gib = 1_073_741_824.0
        let t0 = Date(timeIntervalSince1970: 2_000_000)
        func busy(_ pct: Double) -> [String: Any] { ["cpu": ["totalPct": pct], "gpu": ["pct": pct]] }

        // Amber before a sleep is not carried over it: amber means 30 s busy since the gap.
        let j = StatusIcon.Judge()
        var s = StatusIcon.State(cpu: 0, gpu: 0, ram: 0)
        for t in stride(from: 0.0, through: 32, by: 2) { s = j.state(from: busy(90), now: t0 + t) }
        let amberBefore = s.level(.cpu) == .warn && s.level(.gpu) == .warn
        s = j.state(from: busy(80), now: t0 + 92)   // 60 s asleep, then 80%: under the line amber comes on at
        check("judge: a CPU or GPU dial amber before a sleep starts calm after it, even at 80%",
              amberBefore && s.level(.cpu) == .ok && s.level(.gpu) == .ok && j.block["cpu"] as? String == "ok", "before \(amberBefore), after \(s)")
        for t in stride(from: 94.0, through: 124, by: 2) { s = j.state(from: busy(90), now: t0 + t) }
        check("judge: ...and turns amber again after 30 s busy", s.level(.cpu) == .warn && s.level(.gpu) == .warn, "\(s)")
        s = j.state(from: busy(80), now: t0 + 126)
        check("judge: with no gap, amber holds at 80% (it lets go under 75%)", s.level(.cpu) == .warn && s.level(.gpu) == .warn, "\(s)")

        // The clock set back an hour: the busy clock must not be left an hour in the future.
        let k = StatusIcon.Judge()
        _ = k.state(from: busy(90), now: t0 + 3600)
        for t in stride(from: 0.0, through: 32, by: 2) { s = k.state(from: busy(90), now: t0 + t) }
        check("judge: a clock set back doesn't hold amber off", s.level(.cpu) == .warn, "\(s)")

        // Free space not known for a moment: the disk's verdict holds, calm or not.
        let d = StatusIcon.Judge()
        var t = 0.0
        func disk(_ freePct: Double?) -> Severity {
            t += 2
            var block: [String: Any] = ["totalBytes": 100 * gib, "freeBytes": NSNull()]
            if let freePct { block["freeBytes"] = freePct * gib }
            return d.state(from: ["disk": block], now: t0 + t).level(.disk)
        }
        let walk: [(Double?, Severity)] = [(50, .ok), (nil, .ok), (9, .warn), (nil, .warn), (Double.nan, .warn), (11, .warn), (13, .ok),
                                           (2, .critical), (nil, .critical), (3.5, .critical), (4.5, .warn), (12.5, .ok)]
        let got = walk.map { disk($0.0) }
        check("judge: disk space not known keeps the last verdict; in under 10% / 3% free, out at 12% / 4%",
              got == walk.map { $0.1 }, "\(got)")

        // Nothing, or numbers that aren't numbers: no crash, nothing colored, needles on the dial.
        let e = StatusIcon.Judge()
        let empty = e.state(from: [:], now: t0)
        check("judge: an empty snapshot colors nothing and puts every needle at 0",
              empty == StatusIcon.State(cpu: 0, gpu: 0, ram: 0) && Set(e.block.values.compactMap { $0 as? String }) == ["ok"], "\(empty) \(e.block)")
        let odd = e.state(from: ["cpu": ["totalPct": Double.nan], "gpu": ["pct": Double.infinity],
                                 "memory": ["totalBytes": 16 * gib, "usedBytes": Double.nan, "pressurePct": Double.nan, "swapUsedBytes": Double.nan],
                                 "energy": ["thermal": NSNull()]], now: t0 + 2)
        check("judge: NaN or infinite numbers color nothing and keep the needles on the dial",
              odd.levels.isEmpty && [odd.cpu, odd.gpu, odd.ram].allSatisfy { (0...100).contains($0) }, "\(odd)")

        // Heat and low disk at once: the worse one shows, heat on a tie.
        func takeover(heat: Severity, disk: Severity) -> Area? {
            var levels: [Area: Severity] = [:]
            if heat > .ok { levels[.heat] = heat }
            if disk > .ok { levels[.disk] = disk }
            return StatusIcon.State(cpu: 0, gpu: 0, ram: 0, levels: levels).takeover
        }
        check("icon: heat or low disk, the worse one takes over (heat on a tie); neither, the dials",
              takeover(heat: .warn, disk: .critical) == .disk && takeover(heat: .critical, disk: .warn) == .heat
              && takeover(heat: .warn, disk: .warn) == .heat && takeover(heat: .critical, disk: .critical) == .heat
              && takeover(heat: .ok, disk: .warn) == .disk && takeover(heat: .warn, disk: .ok) == .heat && takeover(heat: .ok, disk: .ok) == nil)
    }
}
