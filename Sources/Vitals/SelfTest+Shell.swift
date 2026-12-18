import AppKit
import Foundation
import ServiceManagement

/// `Vitals --selftest`, checks for the app shell (AppDelegate, main, Hotkey, Web, saved settings and files).
/// Called from `SelfTest.run()`; use `check(name, ok, detail)` like the checks in SelfTest.swift.
extension SelfTest {
    static func shellChecks() {
        arguments()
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
}
