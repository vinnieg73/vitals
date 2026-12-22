import AppKit
import ServiceManagement

// Vitals: what Activity Monitor shows, every stat up front, in the menu bar.
//   Vitals                                                  the menu bar app
//   Vitals --dump [--bench]                                 print one snapshot (DATA.md) and exit
//   Vitals --render <page> <out.png> [light|dark] [--warm <s>]  page off screen to PNG
//                                                           (page "menubar": every menu bar icon state)
//                                                           (--warm: sample live for <s> seconds first)
//   Vitals ... --fake-dock <none|today|busy|look>           with --dump or --render: a made-up dock in the Dock row (testing only)
//   Vitals --login-status                                   print the Open at Login status (read only) and exit:
//                                                           enabled, requiresApproval, notRegistered or notFound
//   Vitals --selftest                                       check the baseline, busy-clock and sampler rules, exit 1 on a failure
//   Vitals --soak [<minutes> [page]]                        live page off screen; prints memory every 30 s (6 min, window)
//   Vitals --status-log [--status-test]                     the menu bar app, printing the icon's width on every change
//                                                           (--status-test: cycle through every icon state)
// A wrong or missing argument prints what's wrong and exits 2 (`Flags.problem`); it never starts the menu bar app.

/// The options Vitals knows. Anything else starting with "--" is refused: before 2026-11-10 an option the build
/// didn't know fell through and started a second menu bar copy (two icons, 2026-11-05).
enum Flags {
    static let known: Set<String> = ["--dump", "--bench", "--render", "--warm", "--login-status", "--selftest", "--soak",
                                     "--status-log", "--status-test", "--fake-dock"]
    /// The options that pick what Vitals does, one at a time. With none, it's the menu bar app.
    static let modes = ["--dump", "--render", "--login-status", "--selftest", "--soak", "--status-log"]
    /// Options that only mean something beside their mode.
    static let companions: [(option: String, mode: String)] = [("--bench", "--dump"), ("--warm", "--render"), ("--status-test", "--status-log")]
    static let fakeDockUsage = "usage: --fake-dock <\(Dock.fakeStates.joined(separator: "|"))>, with --dump or --render"
    static let renderPages: Set<String> = ["window", "popover", "help", "menubar"]
    static let soakPages: Set<String> = ["window", "popover", "help"]
    static let renderUsage = "usage: Vitals --render <window|popover|help|menubar> <out.png> [light|dark] [--warm <seconds>]"
    static let soakUsage = "usage: Vitals --soak [<minutes> [window|popover|help]]"

    /// The first option in `args` (after the program's own path) that Vitals doesn't know, if any. What macOS
    /// itself may pass starts with one dash and is let through.
    static func unknown(in args: [String]) -> String? {
        args.dropFirst().first { $0.hasPrefix("--") && !known.contains($0) }
    }

    /// The plain words that follow `option` in `args`, up to the next option ("--render window out.png dark" gives
    /// window, out.png, dark).
    static func values(after option: String, in args: [String]) -> [String] {
        guard let i = args.firstIndex(of: option) else { return [] }
        return Array(args[(i + 1)...].prefix { !$0.hasPrefix("--") })
    }

    /// A page name as typed ("window" or "window.html").
    static func page(_ name: String) -> String { name.hasSuffix(".html") ? String(name.dropLast(5)) : name }

    /// What's wrong with `args`, as one line for the terminal, or nil when they're fine. Checked before anything
    /// starts, so a mistake exits 2 with a message: it never starts the menu bar app, or a render that can't work.
    static func problem(in args: [String]) -> String? {
        if let bad = unknown(in: args) { return "unknown option \(bad). Known: \(known.sorted().joined(separator: " "))" }
        let given = modes.filter { args.contains($0) }
        if given.count > 1 { return "\(given.joined(separator: " and ")) can't be used together" }
        for c in companions where args.contains(c.option) && !args.contains(c.mode) { return "\(c.option) only goes with \(c.mode)" }
        if let i = args.firstIndex(of: "--fake-dock") {
            guard args.contains("--dump") || args.contains("--render") else { return "--fake-dock only goes with --dump or --render" }
            guard args.count > i + 1, Dock.fakeStates.contains(args[i + 1]) else { return fakeDockUsage }
        }
        if args.contains("--render") {
            let v = values(after: "--render", in: args)
            guard v.count >= 2, renderPages.contains(page(v[0])) else { return renderUsage }
            if v.count >= 3, v[2] != "light", v[2] != "dark" { return "\(v[2]) is not light or dark. \(renderUsage)" }
            if v.count > 3 { return "\(v[3]) is one argument too many. \(renderUsage)" }
        }
        if let i = args.firstIndex(of: "--warm") {
            guard args.count > i + 1, let s = Double(args[i + 1]), s.isFinite, s >= 0 else { return "--warm needs a number of seconds. \(renderUsage)" }
        }
        if args.contains("--soak") {
            let v = values(after: "--soak", in: args)
            if let m = v.first, !(Double(m).map({ $0.isFinite && $0 > 0 }) ?? false) { return "\(m) is not a number of minutes. \(soakUsage)" }
            if v.count >= 2, !soakPages.contains(page(v[1])) { return "\(v[1]) is not a page. \(soakUsage)" }
            if v.count > 2 { return "\(v[2]) is one argument too many. \(soakUsage)" }
        }
        return nil
    }

    /// Whether a Vitals started with `args` is the menu bar app (no option, or the menu bar's own test options), not
    /// a command-line run (--dump, --render, --soak, --selftest...) that never shows in the menu bar.
    static func isMenuBarApp(_ args: [String]) -> Bool {
        !args.dropFirst().contains { $0.hasPrefix("--") && $0 != "--status-log" && $0 != "--status-test" }
    }
}

let args = CommandLine.arguments
if let problem = Flags.problem(in: args) {
    FileHandle.standardError.write(Data("Vitals: \(problem)\n".utf8))
    exit(2)
}
// A made-up dock for the Dock row (checked by Flags.problem); every sample in this run then shows it.
if let i = args.firstIndex(of: "--fake-dock") { Dock.fakeState = args[i + 1] }
if args.contains("--dump") {
    Dump.run()
}
if args.contains("--login-status") {
    print(AppDelegate.loginStatusName(SMAppService.mainApp.status))
    exit(0)
}
if args.contains("--selftest") {
    SelfTest.run()
}

MainActor.assumeIsolated {
    let app = NSApplication.shared
    if args.contains("--soak") {
        let v = Flags.values(after: "--soak", in: args)
        let minutes = v.first.flatMap { Double($0) } ?? 6
        let s = Soak(minutes: minutes, page: v.count > 1 ? Flags.page(v[1]) : "window")
        app.delegate = s
        withExtendedLifetime(s) { app.run() }
    } else if args.contains("--render") {
        let v = Flags.values(after: "--render", in: args)   // page, out.png, light|dark (checked by Flags.problem)
        let dark = v.count > 2 && v[2] == "dark"
        if Flags.page(v[0]) == "menubar" { exit(MenuBarPreview.render(to: v[1], dark: dark) ? 0 : 1) }
        let warm = args.firstIndex(of: "--warm").flatMap { args.count > $0 + 1 ? Double(args[$0 + 1]) : nil } ?? 0
        let r = Renderer(page: Flags.page(v[0]), out: v[1], dark: dark, warm: warm)
        app.delegate = r
        withExtendedLifetime(r) { app.run() }
    } else {
        // Already in the menu bar (another copy, or this one opened again from somewhere else): leave it to the copy
        // that was there first, quietly, instead of a second icon. A --status-log test copy says so and fails.
        if let first = AppDelegate.olderCopy() {
            let note = "Vitals: another copy is already running (pid \(first)); this one quits"
            NSLog("%@", note)
            FileHandle.standardError.write(Data((note + "\n").utf8))
            exit(args.contains("--status-log") ? 1 : 0)
        }
        let delegate = AppDelegate()
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }
}
