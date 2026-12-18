import AppKit

/// The menu bar item's look, from the snapshot. A picture only: never a number or any other text that changes,
/// and always one fixed width (`fixedLength`; every state is the same 58 x 22 pt picture), so the menu bar never
/// re-lays out and other icons don't slide in and out from behind the notch.
///   normally: three dials, CPU / GPU / RAM, each with its name under it (needles at CPU %, GPU % and
///             memory used %). All calm: a template image that follows the menu bar's color. A strained
///             dial and its name turn amber, red when critical; several can be colored at once.
///   heat or disk strained (no dial for them): that area's symbol instead of the dials, itself amber, or red
///             when critical, the way a strained dial is. No dot or badge (Vinnie, 2026-10-28). Beside the symbol,
///             two short fixed words say what it is: "DISK LOW", "DISK FULL" when critical, "MAC HOT". They are
///             part of the picture, in its color; they never change while the state lasts. (Vinnie's pick,
///             2026-12-14: twice he had to ask what the bare amber drive meant, the second time taking it for a
///             "RAM logo". The dials still give way, so freeing space is what brings them back.)
enum StatusIcon {
    enum Area: Int, CaseIterable {
        case memory, heat, disk, cpu, gpu // no battery: the system's own battery icon covers it

        /// The SF Symbol of a takeover picture. Only heat and disk take over; the others have dials.
        var symbol: String? {
            switch self {
            case .heat: "thermometer.medium"
            case .disk: "internaldrive"
            case .memory, .cpu, .gpu: nil
            }
        }

        /// This area's key in the snapshot's `strain` block.
        var key: String {
            switch self {
            case .memory: "memory"
            case .heat: "heat"
            case .disk: "disk"
            case .cpu: "cpu"
            case .gpu: "gpu"
            }
        }

        var name: String {
            switch self {
            case .memory: "memory"
            case .heat: "heat"
            case .disk: "disk space"
            case .cpu: "CPU"
            case .gpu: "GPU"
            }
        }
    }

    enum Severity: Int, Comparable {
        case ok, warn, critical
        static func < (a: Severity, b: Severity) -> Bool { a.rawValue < b.rawValue }

        /// As the snapshot's `strain` block says it (DATA.md).
        var word: String { self == .critical ? "crit" : self == .warn ? "warn" : "ok" }
        init?(word: String) {
            switch word {
            case "ok": self = .ok
            case "warn": self = .warn
            case "crit": self = .critical
            default: return nil
            }
        }
    }

    struct State: Equatable {
        /// The needles, in whole % (so a needle that moves less than that doesn't redraw).
        var cpu: Int, gpu: Int, ram: Int
        /// Areas that aren't ok.
        var levels: [Area: Severity] = [:]

        func level(_ a: Area) -> Severity { levels[a] ?? .ok }

        init(cpu: Int, gpu: Int, ram: Int, levels: [Area: Severity] = [:]) {
            self.cpu = cpu; self.gpu = gpu; self.ram = ram; self.levels = levels
        }

        /// What the menu bar item shows for a snapshot: the needles from its numbers, the colors from its `strain`
        /// block (worked out once, in the sampler, by `Judge`), the same block the pages color by.
        init(snapshot snap: [String: Any]) {
            func num(_ v: Any?) -> Double? { (v as? NSNumber)?.doubleValue }
            func step(_ pct: Double) -> Int { Int(min(100, max(0, pct)).rounded()) }
            let mem = snap["memory"] as? [String: Any] ?? [:]
            let total = num(mem["totalBytes"]) ?? 0
            ram = step(total > 0 ? (num(mem["usedBytes"]) ?? 0) / total * 100 : 0)
            cpu = step(num((snap["cpu"] as? [String: Any])?["totalPct"]) ?? 0)   // null on the first sample
            gpu = step(num((snap["gpu"] as? [String: Any])?["pct"]) ?? 0)
            let strain = snap["strain"] as? [String: Any] ?? [:]
            for area in Area.allCases {
                if let sev = (strain[area.key] as? String).flatMap(Severity.init(word:)), sev > .ok { levels[area] = sev }
            }
        }

        /// Same colors and every needle within 1%: drawn, the two can't be told apart.
        func looksLike(_ o: State) -> Bool {
            levels == o.levels && abs(cpu - o.cpu) < 2 && abs(gpu - o.gpu) < 2 && abs(ram - o.ram) < 2
        }

        /// Drawn as a template image (calm dials): the menu bar recolors it for light and dark by itself.
        var followsMenuBar: Bool { takeover == nil && StatusIcon.labels.allSatisfy { level($0.0) == .ok } }

        /// Heat or disk, whichever is worse (heat on a tie), when either is strained: shown instead of the dials.
        var takeover: Area? {
            let h = level(.heat), d = level(.disk)
            return h == .ok && d == .ok ? nil : h >= d ? .heat : .disk
        }
    }

    static let amber = NSColor(srgbRed: 0xE0 / 255, green: 0x9A / 255, blue: 0x1D / 255, alpha: 1)
    static let red = NSColor(srgbRed: 0xD0 / 255, green: 0x34 / 255, blue: 0x2C / 255, alpha: 1)

    /// The one place that decides what is strained (amber) or critical (red): the sampler runs it once per sample
    /// and puts the answer in the snapshot's `strain` block, which the menu bar item and the pages both draw from,
    /// so they can't disagree. Remembers each area's last severity so a value hovering at a line doesn't flicker
    /// (each line is lower on the way out than on the way in), and how long CPU and GPU have been busy. Used only
    /// from the sampler's queue.
    final class Judge: @unchecked Sendable {
        private var last: [Area: Severity] = [:]
        private var busySince: [Area: Date] = [:]
        private var lastAt: Date?
        /// The swap number's own color (the pages'): amber at the swap line, red when memory is critical and swap
        /// is at its critical line; both let go 1 GiB lower, like the memory level they feed.
        private(set) var swap: Severity = .ok

        func state(from snap: [String: Any], now: Date = Date()) -> State {
            // After a sleep or a resting stretch the "busy for 30 s" clocks start over: time asleep isn't busy time.
            // A CPU or GPU dial that was amber before starts calm too, so amber always means 30 s busy since the
            // gap (held, it would stay amber at 75% on waking without having earned it). A clock set back counts
            // as a gap, or a busy clock started "in the future" would hold amber off until the clock caught up.
            if let lastAt, now.timeIntervalSince(lastAt) > 10 || now < lastAt {
                busySince = [:]
                last[.cpu] = nil
                last[.gpu] = nil
            }
            lastAt = now
            var current: [Area: Severity] = [:]
            for area in Area.allCases { current[area] = judge(area, snap, was: last[area] ?? .ok, now: now) }
            last = current
            var withLevels = snap
            withLevels["strain"] = Self.block(current, swap: swap)
            return State(snapshot: withLevels)
        }

        /// The snapshot's `strain` block for the last `state(from:)`: every area and the swap number, as
        /// "ok" / "warn" / "crit".
        var block: [String: Any] { Self.block(last, swap: swap) }

        private static func block(_ levels: [Area: Severity], swap: Severity) -> [String: Any] {
            var out: [String: Any] = ["swap": swap.word]
            for area in Area.allCases { out[area.key] = (levels[area] ?? .ok).word }
            return out
        }

        private func judge(_ area: Area, _ snap: [String: Any], was: Severity, now: Date) -> Severity {
            switch area {
            case .memory:
                // Swap by size, not by how full the swap files are: macOS adds a
                // 1 GB file only when the ones it has are nearly full, so "% full" is nearly always high.
                // Strained: level warn, pressure 70+, or swap at max(4 GiB, 45% of RAM). Critical: level
                // critical, or pressure 85+ with swap at 75% of RAM. Strained clears under pressure 65 and
                // 1 GiB under the swap line; critical clears under pressure 80 or 1 GiB under its swap line.
                let m = snap["memory"] as? [String: Any] ?? [:]
                let level = m["level"] as? String
                let p = num(m["pressurePct"]) ?? 0
                let swap = num(m["swapUsedBytes"]) ?? 0
                let gib = 1_073_741_824.0
                let ram = num(m["totalBytes"]).flatMap { $0 > 0 ? $0 : nil } ?? 16 * gib // as the pages, if unknown
                let warnAt = max(4 * gib, 0.45 * ram), critAt = 0.75 * ram
                let crit = was == .critical, held = was >= .warn
                let now: Severity
                if level == "critical" || (p >= (crit ? 80 : 85) && swap >= (crit ? critAt - gib : critAt)) { now = .critical }
                else if level == "warn" || p >= (held ? 65 : 70) || swap >= (held ? warnAt - gib : warnAt) { now = .warn }
                else { now = .ok }
                if now == .critical && swap >= (self.swap == .critical ? critAt - gib : critAt) { self.swap = .critical }
                else if swap >= (self.swap >= .warn ? warnAt - gib : warnAt) { self.swap = .warn }
                else { self.swap = .ok }
                return now
            case .heat:
                switch (snap["energy"] as? [String: Any])?["thermal"] as? String {
                case "critical": return .critical
                case "serious": return .warn
                default: return .ok
                }
            case .disk:
                let d = snap["disk"] as? [String: Any] ?? [:]
                // Free space not known this minute (the volume didn't answer): keep the last verdict, so a showing
                // "DISK LOW" doesn't give way to the dials for a minute and come back.
                guard let total = num(d["totalBytes"]), total > 0, let free = num(d["freeBytes"]), free.isFinite else { return was }
                let frac = free / total
                if frac < (was == .critical ? 0.04 : 0.03) { return .critical }
                if frac < (was >= .warn ? 0.12 : 0.10) { return .warn }
                return .ok
            case .cpu, .gpu:
                // Strained once it has been at 85% or more for 30 s; leaves under 75%. Never critical.
                let total = area == .cpu ? num((snap["cpu"] as? [String: Any])?["totalPct"]) ?? 0
                    : num((snap["gpu"] as? [String: Any])?["pct"]) ?? 0
                if total >= 85 { busySince[area] = busySince[area] ?? now } else if total < 75 || was == .ok { busySince[area] = nil }
                if was >= .warn { return total >= 75 ? .warn : .ok }
                if let since = busySince[area], now.timeIntervalSince(since) >= 30 { return .warn }
                return .ok
            }
        }

        private func num(_ v: Any?) -> Double? { (v as? NSNumber)?.doubleValue }
    }

    fileprivate static let labels: [(Area, String)] = [(.cpu, "CPU"), (.gpu, "GPU"), (.memory, "RAM")]

    /// Every kind of state the item can show, for measuring and for previews.
    static let allStates: [State] = {
        func st(_ cpu: Int, _ gpu: Int, _ ram: Int, _ levels: [Area: Severity] = [:]) -> State {
            State(cpu: cpu, gpu: gpu, ram: ram, levels: levels)
        }
        return [
            st(38, 10, 80), st(0, 0, 0), st(100, 100, 100),
            st(40, 12, 94, [.memory: .warn]), st(40, 12, 96, [.memory: .critical]),
            st(92, 30, 80, [.cpu: .warn]), st(45, 91, 80, [.gpu: .warn]), st(92, 30, 96, [.cpu: .warn, .memory: .critical]),
            st(38, 10, 80, [.heat: .warn]), st(38, 10, 80, [.heat: .critical]),
            st(38, 10, 80, [.disk: .warn]), st(38, 10, 80, [.disk: .critical]),
        ]
    }()

    /// The states the Help page pictures (`--render menubar`).
    static let helpStates: [State] = [0, 3, 4, 5, 6, 8, 9, 10, 11].map { allStates[$0] }

    /// The widest the button gets, measured over every state on the real button.
    static func fixedLength(for button: NSStatusBarButton) -> CGFloat {
        var widest: CGFloat = 0
        for state in allStates {
            apply(state, to: button)
            widest = max(widest, button.fittingSize.width)
        }
        return ceil(widest)
    }

    /// Draws `state` for the button's current appearance (call again when that changes: a non-template
    /// image's colors are fixed when it's made).
    static func apply(_ state: State, to button: NSStatusBarButton) {
        let tip = tooltip(state)
        // A takeover picture is drawn once and kept (`takeoverPicture`): while it shows, needles moving behind it
        // change only the tooltip, and the menu bar isn't given a new image to draw (DISK LOW can last for days).
        let image = state.takeover.map { takeoverPicture($0, critical: state.level($0) == .critical) }
            ?? dials(state, appearance: button.effectiveAppearance)
        if button.image !== image { button.image = image }
        if !button.title.isEmpty { button.title = "" }
        if button.imagePosition != .imageOnly { button.imagePosition = .imageOnly }
        // Setting the tooltip hides one that's showing: only when the words change.
        if button.toolTip != tip { button.toolTip = tip }
        if button.accessibilityLabel() != tip { button.setAccessibilityLabel(tip) }
    }

    /// The tooltip, also what VoiceOver reads: the three numbers, then what is wrong in plain words, the picture's
    /// own first (heat or disk when it took over), then the dials left to right. Heat and disk say what their
    /// picture says ("Mac hot", "disk space low"), not "heat strained".
    static func tooltip(_ state: State) -> String {
        let tip = "Vitals: CPU \(state.cpu)%, GPU \(state.gpu)%, memory \(state.ram)% used"
        let order: [Area] = (state.takeover.map { [$0] } ?? []) + [Area.heat, .disk, .cpu, .gpu, .memory].filter { $0 != state.takeover }
        let wrong = order.compactMap { area -> String? in
            let critical = state.level(area) == .critical
            switch (area, state.level(area)) {
            case (_, .ok): return nil
            case (.heat, _): return critical ? "Mac overheating" : "Mac hot"
            case (.disk, _): return critical ? "disk almost full" : "disk space low"
            default: return "\(area.name) \(critical ? "critical" : "strained")"
            }
        }
        return wrong.isEmpty ? tip : tip + " — " + wrong.joined(separator: ", ")
    }

    /// Every picture the item shows is this size, in points: the dials and the heat / disk takeover alike. That is
    /// what keeps the item one width.
    static let size = NSSize(width: 58, height: 22)

    /// The three dials with their names under them. Template (follows the menu bar) when nothing is strained.
    static func dials(_ state: State, appearance: NSAppearance) -> NSImage {
        let calm = state.followsMenuBar
        let pcts = [state.cpu, state.gpu, state.ram]
        let img = NSImage(size: size, flipped: true) { _ in
            appearance.performAsCurrentDrawingAppearance {
                for (i, (area, name)) in labels.enumerated() {
                    let sev = state.level(area)
                    let ink: NSColor = calm ? .black : .labelColor
                    let color = sev == .critical ? red : sev == .warn ? amber : ink
                    let label = sev > .ok ? color : calm ? NSColor.black.withAlphaComponent(0.6) : .secondaryLabelColor
                    let cx = 9 + CGFloat(i) * 20
                    drawDial(center: NSPoint(x: cx, y: 10.9), radius: 6.9, pct: Double(pcts[i]), color: color)
                    let font = NSFont.systemFont(ofSize: 7, weight: .semibold)
                    let text = NSAttributedString(string: name, attributes: [.font: font, .foregroundColor: label])
                    text.draw(at: NSPoint(x: cx - text.size().width / 2, y: 19.6 - font.ascender))
                }
            }
            return true
        }
        img.isTemplate = calm
        return img
    }

    /// A gauge with the needle at `pct` (0–100), y down: the arc runs from 190° to -10°.
    private static func drawDial(center c: NSPoint, radius r: CGFloat, pct: Double, color: NSColor) {
        func shapes(_ ink: NSColor) {
            ink.setStroke()
            ink.setFill()
            let arc = NSBezierPath()
            // Flipped: angles go clockwise on screen, so draw the top half from 170° to 370°.
            arc.appendArc(withCenter: c, radius: r, startAngle: 170, endAngle: 370, clockwise: false)
            arc.lineWidth = 1.7
            arc.lineCapStyle = .round
            arc.stroke()
            let angle = (190 - 200 * CGFloat(min(100, max(0, pct))) / 100) * .pi / 180
            let needle = NSBezierPath()
            needle.move(to: c)
            needle.line(to: NSPoint(x: c.x + cos(angle) * (r - 2.1), y: c.y - sin(angle) * (r - 2.1)))
            needle.lineWidth = 1.7
            needle.lineCapStyle = .round
            needle.stroke()
            NSBezierPath(ovalIn: NSRect(x: c.x - 1.6, y: c.y - 1.6, width: 3.2, height: 3.2)).fill()
        }
        // A see-through ink (`labelColor`: the gray dials beside a strained one) drawn shape by shape doubles up
        // where the needle crosses the hub, a darker blot the calm (template) dials don't have. Draw it opaque in
        // a layer and give the layer the ink's alpha, so every pixel of the dial gets it once.
        if let rgb = color.usingColorSpace(.sRGB), rgb.alphaComponent < 1, let cg = NSGraphicsContext.current?.cgContext {
            cg.saveGState()
            cg.setAlpha(rgb.alphaComponent)
            cg.beginTransparencyLayer(auxiliaryInfo: nil)
            shapes(rgb.withAlphaComponent(1))
            cg.endTransparencyLayer()
            cg.restoreGState()
        } else {
            shapes(color)
        }
    }

    /// The two fixed words beside a takeover symbol: what it is, then how bad.
    static func words(_ area: Area, critical: Bool) -> (top: String, bottom: String) {
        area == .disk ? ("DISK", critical ? "FULL" : "LOW") : ("MAC", "HOT")
    }

    /// The two takeover symbols, each with where its drawing sits inside its own image (in the image's points,
    /// y down). An SF Symbol comes with empty room around the drawing, different for each one, so sizes and gaps are
    /// set from the drawing itself. Measured once.
    private static let glyphConfig = NSImage.SymbolConfiguration(pointSize: 15, weight: .medium)
    private static let glyphs: [Area: (image: NSImage, ink: NSRect)] = {
        var out: [Area: (image: NSImage, ink: NSRect)] = [:]
        for area in [Area.heat, .disk] {
            guard let name = area.symbol, let image = NSImage(systemSymbolName: name, accessibilityDescription: area.name)?
                .withSymbolConfiguration(glyphConfig) else { continue }
            let k = 8, w = Int(ceil(image.size.width)) * k, h = Int(ceil(image.size.height)) * k
            guard w > 0, h > 0,
                  let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: w, pixelsHigh: h, bitsPerSample: 8, samplesPerPixel: 4,
                                             hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
                  case _ = { rep.size = NSSize(width: w / k, height: h / k) }(),   // in points, before the context is made from it
                  let context = NSGraphicsContext(bitmapImageRep: rep) else { continue }
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = context
            image.draw(in: NSRect(origin: .zero, size: image.size))
            NSGraphicsContext.restoreGraphicsState()
            guard let data = rep.bitmapData else { continue }
            var x0 = w, x1 = -1, y0 = h, y1 = -1   // bitmap rows run top to bottom
            for y in 0..<h { for x in 0..<w where data[y * rep.bytesPerRow + x * 4 + 3] > 24 {
                x0 = min(x0, x); x1 = max(x1, x); y0 = min(y0, y); y1 = max(y1, y)
            } }
            guard x1 >= x0, y1 >= y0 else { continue }
            let f = CGFloat(k)
            out[area] = (image, NSRect(x: CGFloat(x0) / f, y: CGFloat(y0) / f, width: CGFloat(x1 - x0 + 1) / f, height: CGFloat(y1 - y0 + 1) / f))
        }
        return out
    }()

    /// The four takeover pictures (heat and disk, strained and critical), each drawn once. Their colors and words are
    /// fixed, so one picture serves a light and a dark menu bar and every needle position behind it.
    private static let takeovers: [Area: (warn: NSImage, critical: NSImage)] = {
        var out: [Area: (warn: NSImage, critical: NSImage)] = [:]
        for area in [Area.heat, .disk] { out[area] = (symbol(area, critical: false), symbol(area, critical: true)) }
        return out
    }()

    static func takeoverPicture(_ area: Area, critical: Bool) -> NSImage {
        guard let pair = takeovers[area] else { return symbol(area, critical: critical) }
        return critical ? pair.critical : pair.warn
    }

    /// The heat / disk takeover: the area's SF Symbol with its two words to the right, all amber (red when
    /// critical). The colors are fixed, so it looks the same on a light and a dark menu bar. The same size as the
    /// dials' picture, with the symbol-and-words group centered in it.
    static func symbol(_ area: Area, critical: Bool) -> NSImage {
        let color = critical ? red : amber
        let (top, bottom) = words(area, critical: critical)
        let glyph = glyphs[area]   // measured here, not in the middle of drawing
        return NSImage(size: size, flipped: true) { _ in
            let font = NSFont.systemFont(ofSize: 7.5, weight: .semibold)
            let lines = [top, bottom].map {
                NSAttributedString(string: $0, attributes: [.font: font, .foregroundColor: color, .kern: 0.2])
            }
            let textWidth = (lines.map { $0.size().width }.max() ?? 0) - 0.2   // no tracking after the last letter
            // the drawing's box: a drive is wide and low, a thermometer narrow and tall
            let box = area == .disk ? NSSize(width: 20, height: 13) : NSSize(width: 12, height: 16)
            let ink = glyph?.ink ?? NSRect(origin: .zero, size: box)
            let scale = min(box.width / ink.width, box.height / ink.height)
            let w = ink.width * scale, h = ink.height * scale, gap: CGFloat = 5
            // centered as a group, on a half point so its edges stay sharp on a Retina menu bar
            let left = ((size.width - (w + gap + textWidth)) / 2 * 2).rounded() / 2
            if let glyph {
                // place the whole symbol image so that its drawing lands in (left, middle)
                let whole = NSRect(x: left - ink.minX * scale, y: (size.height - h) / 2 - ink.minY * scale,
                                   width: glyph.image.size.width * scale, height: glyph.image.size.height * scale)
                glyph.image.withSymbolConfiguration(glyphConfig.applying(NSImage.SymbolConfiguration(paletteColors: [color])))?
                    .draw(in: whole, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
            }
            // baselines (y down) that put the two lines evenly around the picture's middle, where the dials sit
            for (line, baseline) in zip(lines, [9.5, 17.5] as [CGFloat]) {
                line.draw(at: NSPoint(x: left + w + gap, y: baseline - font.ascender))
            }
            return true
        }
    }
}
