import AppKit
import Carbon.HIToolbox
import Foundation
import ServiceManagement

/// `Vitals --selftest`, checks for the app shell (AppDelegate, main, Hotkey, Web, saved settings and files).
/// Called from `SelfTest.run()`; use `check(name, ok, detail)` like the checks in SelfTest.swift.
extension SelfTest {
    static func shellChecks() {
        arguments()
        oneCopy()
        shellMisc()
    }

    /// A wrong or missing argument stops with a message (exit 2) and never starts the menu bar app.
    private static func arguments() {
        func ok(_ a: [String]) -> Bool { Flags.problem(in: ["Vitals"] + a) == nil }
        func bad(_ a: [String]) -> String { Flags.problem(in: ["Vitals"] + a) ?? "" }
        check("args: the menu bar app and every documented use pass",
              ok([]) && ok(["--dump"]) && ok(["--dump", "--bench"]) && ok(["--selftest"]) && ok(["--login-status"])
              && ok(["--render", "window", "out.png"]) && ok(["--render", "popover", "o.png", "dark"])
              && ok(["--render", "window", "out.png", "light", "--warm", "40"]) && ok(["--render", "window.html", "o.png", "--warm", "0"])
              && ok(["--render", "menubar", "m.png", "dark"]) && ok(["--soak"]) && ok(["--soak", "6"]) && ok(["--soak", "0.5", "popover"])
              && ok(["--status-log"]) && ok(["--status-log", "--status-test"]) && ok(["-NSDocumentRevisionsDebugMode", "YES"]))
        check("args: an unknown option still names it", bad(["--scan"]).hasPrefix("unknown option --scan"), bad(["--scan"]))
        check("args: --render without a file, or with a page that doesn't exist, shows how to use it",
              bad(["--render"]).hasPrefix("usage:") && bad(["--render", "window"]).hasPrefix("usage:")
              && bad(["--render", "settings", "o.png"]).hasPrefix("usage:") && bad(["--render", "window", "--warm", "4"]).hasPrefix("usage:"),
              bad(["--render", "window"]))
        check("args: a look other than light or dark is refused", bad(["--render", "window", "o.png", "dim"]).hasPrefix("dim is not light or dark"))
        check("args: --warm needs a number", !bad(["--render", "window", "o.png", "--warm"]).isEmpty
              && !bad(["--render", "window", "o.png", "--warm", "soon"]).isEmpty && !bad(["--render", "window", "o.png", "--warm", "-5"]).isEmpty)
        check("args: --soak needs minutes and a real page", bad(["--soak", "window"]).hasPrefix("window is not a number")
              && bad(["--soak", "6", "dash"]).hasPrefix("dash is not a page") && !bad(["--soak", "0"]).isEmpty)
        check("args: an option without its mode doesn't start the app", bad(["--bench"]) == "--bench only goes with --dump"
              && bad(["--warm", "40"]) == "--warm only goes with --render" && bad(["--status-test"]) == "--status-test only goes with --status-log")
        check("args: two modes at once are refused", bad(["--dump", "--selftest"]) == "--dump and --selftest can't be used together",
              bad(["--dump", "--selftest"]))
        check("args: --login-status prints the status's own name",
              AppDelegate.loginStatusName(.enabled) == "enabled" && AppDelegate.loginStatusName(.requiresApproval) == "requiresApproval"
              && AppDelegate.loginStatusName(.notRegistered) == "notRegistered" && AppDelegate.loginStatusName(.notFound) == "notFound")
    }

    /// A second Vitals in the menu bar leaves it to the first instead of showing a second icon.
    private static func oneCopy() {
        typealias A = AppDelegate
        check("one copy: a menu bar copy runs from its own options", Flags.isMenuBarApp(["/Applications/Vitals.app/Contents/MacOS/Vitals"])
              && Flags.isMenuBarApp(["Vitals", "--status-log", "--status-test"]) && Flags.isMenuBarApp(["Vitals", "-psn_0_12345"]))
        check("one copy: --render, --soak, --selftest and --dump runs aren't in the menu bar", !Flags.isMenuBarApp(["Vitals", "--render", "window", "o.png"])
              && !Flags.isMenuBarApp(["Vitals", "--soak", "6"]) && !Flags.isMenuBarApp(["Vitals", "--selftest"]) && !Flags.isMenuBarApp(["Vitals", "--dump"]))
        check("one copy: a newer launch leaves it to the copy that started first",
              A.handsOver(to: 100, args: ["Vitals"], started: 5_000, me: 200, myStart: 9_000))
        check("one copy: ...and the first copy never leaves it to a newer one",
              !A.handsOver(to: 200, args: ["Vitals"], started: 9_000, me: 100, myStart: 5_000))
        check("one copy: a render, soak or selftest running doesn't count",
              !A.handsOver(to: 100, args: ["Vitals", "--soak", "6"], started: 5_000, me: 200, myStart: 9_000))
        check("one copy: a copy whose options can't be read doesn't count", !A.handsOver(to: 100, args: nil, started: 5_000, me: 200, myStart: 9_000))
        check("one copy: two started at the same moment, exactly one stays",
              A.handsOver(to: 100, args: ["Vitals"], started: 7, me: 200, myStart: 7) != A.handsOver(to: 200, args: ["Vitals"], started: 7, me: 100, myStart: 7)
              && A.handsOver(to: 100, args: ["Vitals"], started: nil, me: 200, myStart: nil) != A.handsOver(to: 200, args: ["Vitals"], started: nil, me: 100, myStart: nil))
        check("one copy: never itself", !A.handsOver(to: getpid(), args: ["Vitals"], started: 1, me: getpid(), myStart: 2))
    }

    private static func shellMisc() {
        check("pages: messages count only from a page's main frame showing a local file",
              PageBridge.trusted(isMainFrame: true, url: URL(fileURLWithPath: "/Applications/Vitals.app/Contents/Resources/web/window.html"))
              && !PageBridge.trusted(isMainFrame: false, url: URL(fileURLWithPath: "/tmp/window.html"))
              && !PageBridge.trusted(isMainFrame: true, url: URL(string: "https://example.com/"))
              && !PageBridge.trusted(isMainFrame: true, url: nil))

        let screen = NSRect(x: 1440, y: 0, width: 1920, height: 1055)
        let big = AppDelegate.centred(NSSize(width: 1280, height: 908), in: screen)
        check("window: the first open is centred on the screen asked for", big == NSRect(x: 1760, y: 74, width: 1280, height: 908), "\(big)")
        let small = AppDelegate.centred(NSSize(width: 1280, height: 908), in: NSRect(x: 0, y: 0, width: 1440, height: 875))
        check("window: ...and no bigger than that screen", small == NSRect(x: 80, y: 0, width: 1280, height: 875), "\(small)")

        // An odd shortcut nobody uses (⌃⌥⇧⌘F18): one holder lets go, and the one that was refused gets it on a retry.
        let mods = UInt32(cmdKey | optionKey | controlKey | shiftKey)
        var first: Hotkey? = Hotkey(keyCode: UInt32(kVK_F18), modifiers: mods) {}
        let second = Hotkey(keyCode: UInt32(kVK_F18), modifiers: mods) {}
        let refused = first?.registered == true && !second.registered
        second.retry()
        let stillRefused = !second.registered
        withExtendedLifetime(first) {}   // the first holds it until here...
        first = nil                      // ...and lets go
        second.retry()
        check("hotkey: a shortcut another app held is taken once it lets go (the menu tries again)",
              refused && stillRefused && second.registered, "refused \(refused), still \(stillRefused), now \(second.registered)")
    }
}
