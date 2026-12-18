import AppKit
import ServiceManagement
import WebKit

/// The menu bar app: status item, popover, main window, Help window, menus and the ⌃⌥⌘V hotkey.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuItemValidation, NSWindowDelegate,
    NSPopoverDelegate, WKNavigationDelegate, PageActions {
    private let sampler = Sampler(historyFile: AppDelegate.historyFile(bundlePath: Bundle.main.bundlePath, args: CommandLine.arguments))
    private var termSource: DispatchSourceSignal?
    private lazy var bridge = PageBridge(target: self)
    private var statusItem: NSStatusItem!
    private var popover: NSPopover?
    private var popoverWeb: WKWebView?
    private var popoverDrop: DispatchWorkItem?
    private var restReasons: Set<String> = []
    private var keepAwakeToken: NSObjectProtocol?   // App Nap off while the screens are off, so the 2 s ticks keep coming
    private var window: NSWindow?
    private var windowWeb: WKWebView?
    private var helpWindow: NSWindow?
    private var helpWeb: WKWebView?
    private var pendingHelpSection: String?
    private var hotkey: Hotkey?
    private var lastJSON: String?
    private var lastState: StatusIcon.State?
    private var lastWindowOpen = false
    private var appearanceWatch: NSKeyValueObservation?
    private var barLook: NSAppearance.Name?
    private var lastPageReload = Date.distantPast

    /// Light or dark, as the status item's button sees the menu bar.
    private static func look(_ b: NSStatusBarButton) -> NSAppearance.Name? {
        b.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua])
    }
    /// `--status-log`: print the item's length and button width on every change (for checking it never moves).
    /// `--status-test`: cycle through test states instead of the real one.
    private let statusLog = CommandLine.arguments.contains("--status-log")
    private let statusTest = CommandLine.arguments.contains("--status-test")
    /// Read on the sampler queue: only build the (large) JSON while a page is showing.
    private let live = LockedFlag()

    func applicationDidFinishLaunching(_ note: Notification) {
        NSApp.setActivationPolicy(.accessory)
        buildMenu()

        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem.autosaveName = "Vitals" // so a ⌘-drag to a new spot sticks across relaunches
        if let b = statusItem.button {
            b.target = self
            b.action = #selector(statusClicked)
            b.sendAction(on: [.leftMouseUp, .rightMouseUp])
            // One width for every state, so the menu bar never re-lays out.
            statusItem.length = StatusIcon.fixedLength(for: b)
            StatusIcon.apply(StatusIcon.State(cpu: 0, gpu: 0, ram: 0), to: b)
            logStatus("launch")
            // A strained icon isn't a template, so its colors are drawn for one appearance: redraw when the
            // menu bar flips between light and dark. Only on a real flip: setting the image re-fires this
            // observer, and redrawing on every call looped forever (~95% of a core, 2026-10-19).
            barLook = Self.look(b)
            appearanceWatch = b.observe(\.effectiveAppearance) { [weak self] _, _ in
                DispatchQueue.main.async { MainActor.assumeIsolated {
                    guard let self, let b = self.statusItem.button else { return }
                    let look = Self.look(b)
                    let redraw = look != self.barLook && self.lastState.map { !$0.followsMenuBar } == true
                    self.logStatus("appearance \(look?.rawValue ?? "?")\(look == self.barLook ? " (same)" : "")\(redraw ? ", redrawn" : "")")
                    guard look != self.barLook else { return }
                    self.barLook = look
                    if redraw, let state = self.lastState { StatusIcon.apply(state, to: b) }
                } }
            }
        }
        hotkey = Hotkey { [weak self] in MainActor.assumeIsolated { self?.toggleWindow() } }

        let drawn = DrawnState()
        sampler.onSnapshot = { [weak self, live, statusTest, drawn] snap in
            // Needles from the numbers, colors from the snapshot's `strain` block: the one the pages color by.
            var state = StatusIcon.State(snapshot: snap)
            if statusTest { state = Self.testState() }
            // At this size a needle that moved under 2% looks the same (1% is a third of a pixel at its tip): no redraw.
            let redraw = drawn.state.map { !state.looksLike($0) } ?? true
            if redraw { drawn.state = state }
            let json = live.value ? Self.encode(snap) : nil
            // Nothing to draw and no page to feed: don't wake the main thread at all.
            guard redraw || json != nil else { return }
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.deliver(state: redraw ? state : nil, json: json) } }
        }
        sampler.setWantProcesses(false)
        sampler.start()
        // `kill` (and build.sh's pkill before an install) ends Vitals the same way Quit does, so what
        // applicationWillTerminate saves (the "today" baselines, the long charts) is saved then too.
        signal(SIGTERM, SIG_IGN)
        let term = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
        term.setEventHandler { MainActor.assumeIsolated { NSApp.terminate(nil) } }
        term.resume()
        termSource = term
        watchForRest()
        keepLoginItemOn()
    }

    /// Where the 1-hour / 12-hour charts are kept across restarts: only for the installed copy started the normal
    /// way. A test build, or any run with an option (`--status-log` is the one that gets this far), keeps its charts
    /// in memory and never reads or writes the real file.
    nonisolated static func historyFile(bundlePath: String, args: [String]) -> URL? {
        guard bundlePath == "/Applications/Vitals.app", !args.dropFirst().contains(where: { $0.hasPrefix("--") }) else { return nil }
        return LongHistory.defaultFile
    }

    /// Vitals always opens at login (Vinnie, 2026-11-05) unless he turned it off from the menu. Only the installed
    /// copy does this: a test build run from somewhere else never registers itself.
    private static let loginOffKey = "loginTurnedOffByUser"
    private func keepLoginItemOn() {
        guard Self.isInstalledCopy else { return }
        let off = UserDefaults.standard.bool(forKey: Self.loginOffKey)
        guard Self.shouldRegisterLogin(SMAppService.mainApp.status, turnedOffByUser: off) else { return }
        try? SMAppService.mainApp.register()
    }

    /// Register when it's not registered and he hasn't turned it off. A copy that was never registered reads
    /// `notFound` (seen on his Mac, 2026-11-05), not `notRegistered`: both mean "not in Login Items yet". `enabled` is
    /// done, and `requiresApproval` means he's been asked already (macOS shows it as waiting): leave it, never nag.
    nonisolated static func shouldRegisterLogin(_ status: SMAppService.Status, turnedOffByUser: Bool) -> Bool {
        (status == .notRegistered || status == .notFound) && !turnedOffByUser
    }

    /// `--login-status`: the status as one word, the case's own name.
    nonisolated static func loginStatusName(_ status: SMAppService.Status) -> String {
        switch status {
        case .notRegistered: return "notRegistered"
        case .enabled: return "enabled"
        case .requiresApproval: return "requiresApproval"
        case .notFound: return "notFound"
        @unknown default: return "unknown (\(status.rawValue))"
        }
    }

    /// The pid of a Vitals already in the menu bar for this user that this launch should leave the job to, if any:
    /// two would put two icons in the menu bar and both keep the history file. Command-line runs (--render, --soak,
    /// --selftest...) don't count, and of two copies only the newer one steps aside, so two started at the same
    /// moment can't both quit.
    static func olderCopy() -> pid_t? {
        guard let id = Bundle.main.bundleIdentifier else { return nil }
        let me = getpid(), myStart = ProcessSampler.startTime(me)
        return NSRunningApplication.runningApplications(withBundleIdentifier: id).map(\.processIdentifier).first { pid in
            pid > 0 && pid != me && handsOver(to: pid, args: ProcessSampler.argv(pid), started: ProcessSampler.startTime(pid),
                                              me: me, myStart: myStart)
        }
    }

    /// Whether this copy (`me`, started at `myStart`) should leave the menu bar to the copy `pid`.
    nonisolated static func handsOver(to pid: pid_t, args: [String]?, started: UInt64?, me: pid_t, myStart: UInt64?) -> Bool {
        guard pid != me, let args, Flags.isMenuBarApp(args) else { return false }
        guard let started, let myStart, started != myStart else { return pid < me }
        return started < myStart
    }

    /// Screens asleep (also the lid shut with the Mac kept awake) or the screen locked: Vitals keeps sampling every
    /// 2 s (Vinnie, 2026-10-31), so the charts have no gap when the lid opens. Only another user's session in front
    /// slows the sampler to once a minute (none of it is his to see).
    private func watchForRest() {
        let ws = NSWorkspace.shared.notificationCenter
        let rules: [(NSNotification.Name, String, Bool)] = [
            (NSWorkspace.screensDidSleepNotification, "screens", true), (NSWorkspace.screensDidWakeNotification, "screens", false),
            (NSWorkspace.sessionDidResignActiveNotification, "session", true), (NSWorkspace.sessionDidBecomeActiveNotification, "session", false),
        ]
        for (name, reason, on) in rules {
            ws.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.setRest(reason, on) }
            }
        }
        // About to sleep: a Mac that never wakes this boot (battery ran out) still keeps its charts.
        ws.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.sampler.saveState() }
        }
        // Lock and unlock are distributed notifications, which AppKit holds back while an app isn't the active one,
        // and Vitals almost never is: ask for them right away.
        let dist = DistributedNotificationCenter.default()
        dist.addObserver(self, selector: #selector(screenLocked(_:)), name: .init("com.apple.screenIsLocked"),
                         object: nil, suspensionBehavior: .deliverImmediately)
        dist.addObserver(self, selector: #selector(screenUnlocked(_:)), name: .init("com.apple.screenIsUnlocked"),
                         object: nil, suspensionBehavior: .deliverImmediately)
        // Started while already locked, asleep or switched away (a background install can be): rest now, not
        // only after the next change.
        let session = CGSessionCopyCurrentDictionary() as? [String: Any]
        for reason in Self.restingAtLaunch(session: session, displaysAsleep: CGDisplayIsAsleep(CGMainDisplayID()) != 0) {
            setRest(reason, true)
        }
    }

    @objc private nonisolated func screenLocked(_ n: Notification) {
        DispatchQueue.main.async { [weak self] in MainActor.assumeIsolated { self?.setRest("locked", true) } }
    }
    @objc private nonisolated func screenUnlocked(_ n: Notification) {
        DispatchQueue.main.async { [weak self] in MainActor.assumeIsolated { self?.setRest("locked", false) } }
    }

    /// The rest reasons already true at launch, from the login session's state (CGSessionCopyCurrentDictionary)
    /// and whether the main display sleeps. Unknown counts as awake.
    nonisolated static func restingAtLaunch(session: [String: Any]?, displaysAsleep: Bool) -> [String] {
        var out: [String] = []
        if displaysAsleep { out.append("screens") }
        if (session?["CGSSessionScreenIsLocked"] as? Bool) == true { out.append("locked") }
        if (session?["kCGSSessionOnConsoleKey"] as? Bool) == false { out.append("session") }
        return out
    }

    /// Whether these rest reasons slow the sampler to once a minute: only another user's session in front.
    nonisolated static func slowsSampling(_ reasons: Set<String>) -> Bool { reasons.contains("session") }

    private func setRest(_ reason: String, _ on: Bool) {
        if on { restReasons.insert(reason) } else { restReasons.remove(reason) }
        let slow = Self.slowsSampling(restReasons)
        logStatus("rest \(reason) \(on ? "on" : "off") → \(slow ? "once a minute" : "every 2 s")")
        sampler.setResting(slow)
        // With no screen on, macOS would App Nap Vitals and stretch its timer: say the work matters, without
        // keeping the Mac awake (idle sleep still happens as usual).
        let screensOff = !slow && !restReasons.isDisjoint(with: ["screens", "locked"])
        if screensOff, keepAwakeToken == nil {
            keepAwakeToken = ProcessInfo.processInfo.beginActivity(options: .userInitiatedAllowingIdleSystemSleep,
                                                                    reason: "Vitals keeps its charts up to date")
        } else if !screensOff, let t = keepAwakeToken {
            ProcessInfo.processInfo.endActivity(t)
            keepAwakeToken = nil
        }
    }

    func applicationWillTerminate(_ note: Notification) { sampler.saveState() }

    // Closing the window must not quit a menu bar app.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag { openWindow() }
        return true
    }

    private func logStatus(_ what: String) {
        guard statusLog, let b = statusItem.button else { return }
        let f = b.window?.frame ?? .zero // in screen coordinates
        print(String(format: "%@  length %.1f  button %.1f  fits %.1f  window x %.1f w %.1f  %@", ISO8601DateFormatter().string(from: Date()),
                     statusItem.length, b.frame.width, b.fittingSize.width, f.minX, f.width, what))
        fflush(stdout)
    }

    private nonisolated static let testStates: [StatusIcon.State] = StatusIcon.allStates
    private nonisolated(unsafe) static var testIndex = 0
    private nonisolated static func testState() -> StatusIcon.State {
        testIndex += 1
        return testStates[testIndex % testStates.count]
    }

    nonisolated static func encode(_ snap: [String: Any]) -> String? {
        encodeData(snap).map { String(decoding: $0, as: UTF8.self) }
    }

    /// The snapshot as JSON (the pages, and --dump with `options`).
    nonisolated static func encodeData(_ snap: [String: Any], options: JSONSerialization.WritingOptions = []) -> Data? {
        // A NaN or infinity anywhere makes JSONSerialization throw an exception Swift can't catch (a crash),
        // so check first; if one slipped in, send it as null and say so in the log rather than freeze the pages.
        var obj: Any = snap
        if !JSONSerialization.isValidJSONObject(obj) {
            obj = jsonSafe(obj)
            NSLog("Vitals: snapshot had a value JSON can't hold (NaN, infinity or a non-JSON type); sent as null")
        }
        do {
            return try JSONSerialization.data(withJSONObject: obj, options: options)
        } catch {
            NSLog("Vitals: couldn't turn the snapshot into page data: \(error)")
            return nil
        }
    }

    /// `v` with every non-finite number and non-JSON value replaced by null.
    nonisolated static func jsonSafe(_ v: Any) -> Any {
        switch v {
        case let d as [String: Any]: return d.mapValues { jsonSafe($0) }
        case let a as [Any]: return a.map { jsonSafe($0) }
        case is String, is NSNull: return v
        case let n as NSNumber:
            if CFGetTypeID(n) == CFBooleanGetTypeID() { return n }
            return n.doubleValue.isFinite ? n : NSNull()
        default: return NSNull()
        }
    }

    // MARK: snapshots

    private func deliver(state: StatusIcon.State?, json: String?) {
        if let state, state != lastState, let b = statusItem.button {
            StatusIcon.apply(state, to: b)
            lastState = state
            logStatus("\(state)")
        }
        guard let json else { return }
        lastJSON = json
        for web in liveViews() { push(json, to: web) }
        if popover?.isShown == true { fitPopover() }
    }

    private func liveViews() -> [WKWebView] {
        var out: [WKWebView] = []
        if popover?.isShown == true, let w = popoverWeb { out.append(w) }
        if showing(window), let w = windowWeb { out.append(w) }
        if showing(helpWindow), let w = helpWeb { out.append(w) }
        return out
    }

    /// Open and at least partly in view (not minimized, covered or on another Space).
    private func showing(_ w: NSWindow?) -> Bool {
        guard let w else { return false }
        return w.isVisible && w.occlusionState.contains(.visible)
    }

    private func updateLive() {
        let any = !liveViews().isEmpty
        let was = live.value
        live.value = any
        sampler.setWantProcesses(any)
        let windowOpen = showing(window)
        let windowCame = windowOpen && !lastWindowOpen
        if windowOpen != lastWindowOpen { sampler.setWindowOpen(windowOpen); lastWindowOpen = windowOpen }
        if !any { lastJSON = nil }
        // Fresh rows now rather than in up to 2 s; also when the window comes back while the popover was already
        // open, so its 12-hour charts aren't the last ones it got, shifted.
        if (any && !was) || windowCame { sampler.kick() }
    }

    func pageReady(_ web: WKWebView) {
        // Only a snapshot taken while a page was showing: an older one has stale process rows. If there's none
        // yet, the fresh sample asked for on open arrives in a moment.
        if let json = lastJSON { push(json, to: web) }
        if web === popoverWeb { fitPopover() }
        if web === helpWeb, let s = pendingHelpSection {
            pendingHelpSection = nil
            scrollHelp(to: s)
        }
    }

    // MARK: status item and popover

    @objc private func statusClicked() {
        // Right-click or ⌃-click (the trackpad habit) opens the menu.
        let e = NSApp.currentEvent
        if e?.type == .rightMouseUp || e?.modifierFlags.contains(.control) == true {
            popover?.performClose(nil)
            statusItem.menu = statusMenu()
            statusItem.button?.performClick(nil)
            statusItem.menu = nil
            return
        }
        togglePopover()
    }

    private func togglePopover() {
        if let p = popover, p.isShown { p.performClose(nil); return }
        popoverDrop?.cancel()
        popoverDrop = nil
        if popover == nil {
            let web = makePageView("popover", bridge: bridge, navigation: self)
            let vc = NSViewController()
            vc.view = web
            let p = NSPopover()
            p.behavior = .transient
            p.animates = true
            p.contentViewController = vc
            p.contentSize = NSSize(width: 356, height: 560)
            p.delegate = self
            popover = p
            popoverWeb = web
        }
        guard let p = popover, let b = statusItem.button else { return }
        NSApp.activate()
        p.show(relativeTo: b.bounds, of: b, preferredEdge: .minY)
        p.contentViewController?.view.window?.makeKey()
        updateLive()
        if let w = popoverWeb, let json = lastJSON {
            push(json, to: w)
            fitPopover()
        }
    }

    func popoverDidClose(_ notification: Notification) {
        updateLive()
        // Like the windows, don't keep the page's web process in memory while only the menu bar is used.
        // A minute's grace keeps a quick reopen instant.
        popoverDrop?.cancel()
        let drop = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.dropPopover() } }
        popoverDrop = drop
        DispatchQueue.main.asyncAfter(deadline: .now() + 60, execute: drop)
    }

    private func dropPopover() {
        popoverDrop = nil
        guard let p = popover, !p.isShown else { return }
        p.contentViewController = nil
        popover = nil
        popoverWeb = nil
        logStatus("popover page released")
    }

    /// The page posts no size, so measure where its content ends.
    private func fitPopover() {
        let js = """
        (() => { const b = document.body; if (!b) return 0; let h = 0;
          for (const el of b.children) { const r = el.getBoundingClientRect(); if (r.height > 0) h = Math.max(h, r.bottom + scrollY); }
          const cs = getComputedStyle(b); return Math.ceil(h + parseFloat(cs.paddingBottom || 0) + parseFloat(cs.marginBottom || 0)); })()
        """
        popoverWeb?.evaluateJavaScript(js) { [weak self] result, _ in
            MainActor.assumeIsolated {
                guard let self, let p = self.popover, let h = (result as? NSNumber)?.doubleValue, h > 100 else { return }
                let height = min(820, max(200, h))
                if abs(p.contentSize.height - height) > 1 { p.contentSize = NSSize(width: 356, height: height) }
            }
        }
    }

    // MARK: main window

    @objc func toggleWindow() {
        if let w = window, w.isVisible, NSApp.isActive, w.isKeyWindow { w.performClose(nil) } else { openWindow() }
    }

    @objc func openWindow() {
        popover?.performClose(nil)
        if window == nil {
            let web = makePageView("window", bridge: bridge, navigation: self)
            let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1280, height: 880),
                             styleMask: [.titled, .closable, .miniaturizable, .resizable],
                             backing: .buffered, defer: false)
            w.title = "Vitals"
            w.minSize = NSSize(width: 1100, height: 760)
            w.isReleasedWhenClosed = false
            w.delegate = self
            w.contentView = web
            w.collectionBehavior = [.fullScreenPrimary, .managed]
            place(w, autosave: "VitalsMain")
            window = w
            windowWeb = web
        }
        NSApp.setActivationPolicy(.regular)
        NSApp.activate()
        window?.makeKeyAndOrderFront(nil)
        updateLive()
    }

    /// Where a window opens: where it was last (its size and place are saved under `autosave`), unless that's on
    /// a display that's no longer there; the first time, centred on the screen the mouse is on (the one he clicked
    /// the menu bar on or is working on), no bigger than that screen.
    private func place(_ w: NSWindow, autosave: String) {
        let restored = w.setFrameUsingName(autosave)
        if !restored || !NSScreen.screens.contains(where: { $0.visibleFrame.intersects(w.frame) }) {
            let mouse = NSEvent.mouseLocation
            if let screen = NSScreen.screens.first(where: { $0.frame.contains(mouse) }) ?? NSScreen.main {
                w.setFrame(Self.centred(w.frame.size, in: screen.visibleFrame), display: false)
            } else {
                w.center()
            }
        }
        w.setFrameAutosaveName(autosave)
    }

    /// A frame of `size`, shrunk to fit `area` if need be, centred in it.
    nonisolated static func centred(_ size: NSSize, in area: NSRect) -> NSRect {
        let w = min(size.width, area.width), h = min(size.height, area.height)
        return NSRect(x: (area.midX - w / 2).rounded(), y: (area.midY - h / 2).rounded(), width: w, height: h)
    }

    /// Hidden windows get no updates; when one comes back into view it gets the latest numbers at once.
    func windowDidChangeOcclusionState(_ notification: Notification) {
        guard let w = notification.object as? NSWindow, w === window || w === helpWindow else { return }
        updateLive()   // also takes a fresh sample if nothing was showing
        if showing(w), let web = w === window ? windowWeb : helpWeb, let json = lastJSON { push(json, to: web) }
    }

    func windowWillClose(_ notification: Notification) {
        guard let w = notification.object as? NSWindow else { return }
        if w === window {
            // Drop the page so its web process doesn't sit in memory while only the menu is used.
            w.contentView = nil
            windowWeb = nil
            window = nil
        } else if w === helpWindow {
            w.contentView = nil
            helpWeb = nil
            helpWindow = nil
        }
        DispatchQueue.main.async { MainActor.assumeIsolated {
            self.updateLive()
            if self.window == nil && self.helpWindow == nil { NSApp.setActivationPolicy(.accessory) }
        } }
    }

    // MARK: about

    /// The standard About panel, reading "Version 1.0": the version from the bundle (Support/Info.plist), without
    /// the build number macOS would add in brackets.
    @objc private func showAbout() {
        NSApp.activate()   // he just asked for it (maybe from the menu bar, with another app in front): not behind that app
        NSApp.orderFrontStandardAboutPanel(options: Self.aboutOptions(Bundle.main.infoDictionary ?? [:]))
    }

    nonisolated static func aboutOptions(_ info: [String: Any]) -> [NSApplication.AboutPanelOptionKey: Any] {
        [.applicationVersion: info["CFBundleShortVersionString"] as? String ?? "", .version: ""]
    }

    /// Whether a version and a build number fit the rule: two numbers, build = major × 100 + minor (1.0 = 100).
    nonisolated static func versionFits(_ version: String?, build: String?) -> Bool {
        guard let version, let build = build.flatMap({ Int($0) }) else { return false }
        let parts = version.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 2, parts.allSatisfy({ !$0.isEmpty && $0.allSatisfy(\.isASCII) && $0.allSatisfy(\.isNumber) }),
              let major = Int(parts[0]), let minor = Int(parts[1]), minor < 100 else { return false }
        return build == major * 100 + minor
    }

    // MARK: help

    @objc private func showHelp() { openHelp(section: nil) }

    func openHelp(section: String?) {
        popover?.performClose(nil)
        if helpWindow == nil {
            let web = makePageView("help", bridge: bridge, navigation: self)
            let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 760, height: 860),
                             styleMask: [.titled, .closable, .miniaturizable, .resizable],
                             backing: .buffered, defer: false)
            w.title = "Vitals Help"
            w.minSize = NSSize(width: 520, height: 480)
            w.isReleasedWhenClosed = false
            w.delegate = self
            w.contentView = web
            place(w, autosave: "VitalsHelp")
            helpWindow = w
            helpWeb = web
            pendingHelpSection = section
        } else if let section {
            scrollHelp(to: section)
        }
        NSApp.setActivationPolicy(.regular)
        NSApp.activate()
        helpWindow?.makeKeyAndOrderFront(nil)
        updateLive()
    }

    private func scrollHelp(to section: String) {
        guard let data = try? JSONSerialization.data(withJSONObject: [section]), let arr = String(data: data, encoding: .utf8) else { return }
        helpWeb?.evaluateJavaScript("typeof Vitals !== 'undefined' && Vitals.scrollTo && Vitals.scrollTo(\(arr)[0])")
    }

    // MARK: page actions

    func quitApp() { NSApp.terminate(nil) }

    /// The page has already asked "Quit X?". Polite only: terminate / SIGTERM, never SIGKILL,
    /// and never for root's or other users' processes.
    func quitProcess(pid: Int32, name: String, started: UInt64?) {
        guard pid > 1, pid != getpid() else { return }
        var bsd = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &bsd, size) == size, bsd.pbi_uid != 0, bsd.pbi_uid == getuid() else {
            NSSound.beep()
            return
        }
        // The sheet can sit open a while: if X quit and macOS gave its pid to a new process, leave that one alone.
        guard Self.sameProcess(pid: pid, started: started) else {
            NSSound.beep()
            return
        }
        if let app = NSRunningApplication(processIdentifier: pid) {
            app.terminate()
        } else {
            kill(pid, SIGTERM)
        }
    }

    /// True only if `pid` is still the process that started at `started`.
    nonisolated static func sameProcess(pid: Int32, started: UInt64?) -> Bool {
        guard let started else { return false }
        return ProcessSampler.startTime(pid) == started
    }

    // Links: help.html opens the Help window, window.html the main window, a clicked web link the browser. Nothing
    // else may take a view away from its page.
    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
        guard let url = action.request.url else { return .cancel }
        if url.scheme == "http" || url.scheme == "https" || url.scheme == "mailto" {
            // Only a link he clicked: a page never sends him to the browser by itself.
            if action.navigationType == .linkActivated { NSWorkspace.shared.open(url) }
            return .cancel
        }
        if url.scheme == "about" { return .allow }   // an empty frame: nothing to load
        guard url.isFileURL else { return .cancel }   // data:, javascript:, other apps' schemes
        let own = page(of: webView).map { $0 + ".html" }
        let file = url.lastPathComponent
        if file == own || own == nil { return .allow }   // its own page (first load, #anchors, reload)
        if file == "help.html" { openHelp(section: url.fragment); return .cancel }
        if file == "window.html" { openWindow(); return .cancel }
        return .cancel
    }

    /// Which page a view shows ("window", "popover", "help"), or nil for one that isn't the app's.
    private func page(of web: WKWebView) -> String? {
        web === helpWeb ? "help" : web === windowWeb ? "window" : web === popoverWeb ? "popover" : nil
    }

    /// The page's web process ended (macOS reclaims it under memory pressure, or it crashed): load the page again
    /// rather than leave a blank view until the window is reopened. The page says "ready" and gets the latest numbers.
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        // Not over and over: a page that kills its process as it loads would keep a core busy.
        guard Date().timeIntervalSince(lastPageReload) > 10 else {
            NSLog("Vitals: a page's web process ended again within 10 s; left blank until it's opened again")
            return
        }
        lastPageReload = Date()
        NSLog("Vitals: a page's web process ended; loading it again")
        if let name = page(of: webView) {
            webView.loadFileURL(Pages.url(name), allowingReadAccessTo: Pages.dir)
        } else {
            webView.reload()
        }
    }

    // MARK: menus

    private func buildMenu() {
        let main = NSMenu()

        let appItem = NSMenuItem(); main.addItem(appItem)
        let app = NSMenu()
        app.addItem(withTitle: "About Vitals", action: #selector(showAbout), keyEquivalent: "")
        app.addItem(.separator())
        app.addItem(withTitle: "Open Vitals", action: #selector(openWindow), keyEquivalent: "o")
        app.addItem(.separator())
        app.addItem(withTitle: "Open at Login", action: #selector(toggleLogin), keyEquivalent: "")
        app.addItem(.separator())
        app.addItem(withTitle: "Hide Vitals", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        let others = app.addItem(withTitle: "Hide Others", action: #selector(NSApplication.hideOtherApplications(_:)), keyEquivalent: "h")
        others.keyEquivalentModifierMask = [.command, .option]
        app.addItem(withTitle: "Show All", action: #selector(NSApplication.unhideAllApplications(_:)), keyEquivalent: "")
        app.addItem(.separator())
        app.addItem(withTitle: "Quit Vitals", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = app

        // Edit menu so ⌘C / ⌘V / ⌘A work in the process search field.
        let editItem = NSMenuItem(); main.addItem(editItem)
        let edit = NSMenu(title: "Edit")
        edit.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        edit.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "Z")
        edit.addItem(.separator())
        edit.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editItem.submenu = edit

        let winItem = NSMenuItem(); main.addItem(winItem)
        let win = NSMenu(title: "Window")
        win.addItem(withTitle: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        win.addItem(withTitle: "Zoom", action: #selector(NSWindow.performZoom(_:)), keyEquivalent: "")
        win.addItem(withTitle: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        win.addItem(.separator())
        win.addItem(withTitle: "Bring All to Front", action: #selector(NSApplication.arrangeInFront(_:)), keyEquivalent: "")
        winItem.submenu = win
        NSApp.windowsMenu = win

        let helpItem = NSMenuItem(); main.addItem(helpItem)
        let help = NSMenu(title: "Help")
        help.addItem(withTitle: "Vitals Help", action: #selector(showHelp), keyEquivalent: "?")
        helpItem.submenu = help
        NSApp.helpMenu = help

        NSApp.mainMenu = main
    }

    /// Right-click or ⌃-click on the menu bar item.
    private func statusMenu() -> NSMenu {
        let m = NSMenu()
        // Shows the global hotkey (⌘O only works while Vitals is active), or says another app or macOS has it.
        hotkey?.retry()   // the app that had it may have let go (or quit) since launch
        let byApp = hotkey?.registered != true
        let bySystem = !byApp && hotkey?.takenBySystem == true
        let shortcut = !byApp && !bySystem
        // About first, as in an app's own menu: with no window open, this is the only way to it (and to the version).
        m.addItem(withTitle: "About Vitals", action: #selector(showAbout), keyEquivalent: "").target = self
        m.addItem(.separator())
        let open = m.addItem(withTitle: "Open Vitals", action: #selector(openWindow), keyEquivalent: shortcut ? "v" : "")
        if shortcut { open.keyEquivalentModifierMask = [.control, .option, .command] }
        open.target = self
        if byApp { m.addItem(withTitle: "⌃⌥⌘V is taken by another app", action: nil, keyEquivalent: "") }
        if bySystem { m.addItem(withTitle: "⌃⌥⌘V is taken by a macOS shortcut", action: nil, keyEquivalent: "") }
        m.addItem(withTitle: "Vitals Help", action: #selector(showHelp), keyEquivalent: "?").target = self
        m.addItem(.separator())
        m.addItem(withTitle: "Open at Login", action: #selector(toggleLogin), keyEquivalent: "").target = self
        m.addItem(.separator())
        m.addItem(withTitle: "Quit Vitals", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        return m
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        if item.action == #selector(toggleLogin) {
            let (title, state) = Self.loginItem(SMAppService.mainApp.status)
            item.title = title
            item.state = state
            // Only the installed copy goes in Login Items: a test build ticking it would add a second Vitals there.
            return Self.isInstalledCopy
        }
        return true
    }

    /// Run from /Applications/Vitals.app: the copy that opens at login and keeps the history file.
    static var isInstalledCopy: Bool { Bundle.main.bundlePath == "/Applications/Vitals.app" }

    /// "Open at Login" as the menu shows it. Turned on but not yet allowed in System Settings shows as a dash.
    nonisolated static func loginItem(_ status: SMAppService.Status) -> (String, NSControl.StateValue) {
        switch status {
        case .enabled: return ("Open at Login", .on)
        case .requiresApproval: return ("Open at Login (allow in Settings…)", .mixed)
        default: return ("Open at Login", .off)
        }
    }

    @objc private func toggleLogin() {
        let service = SMAppService.mainApp
        // Waiting on the user: the switch is in System Settings → General → Login Items.
        if service.status == .requiresApproval { SMAppService.openSystemSettingsLoginItems(); return }
        do {
            if service.status == .enabled { try service.unregister() } else { try service.register() }
            // His choice from the menu sticks: off stays off, on goes back to always.
            UserDefaults.standard.set(service.status != .enabled && service.status != .requiresApproval, forKey: Self.loginOffKey)
        } catch {
            if service.status == .requiresApproval { SMAppService.openSystemSettingsLoginItems(); return }
            let alert = NSAlert(error: error)
            alert.messageText = "Couldn't change Open at Login"
            NSApp.activate()   // he just chose it from the menu: in front, not behind the app he was in
            alert.runModal()
            return
        }
        if service.status == .requiresApproval { SMAppService.openSystemSettingsLoginItems() }
    }
}

/// The icon state last sent to be drawn. Used only on the sampler queue.
final class DrawnState: @unchecked Sendable {
    var state: StatusIcon.State?
}

/// A Bool shared between the main thread and the sampler queue.
final class LockedFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var v = false
    var value: Bool {
        get { lock.lock(); defer { lock.unlock() }; return v }
        set { lock.lock(); v = newValue; lock.unlock() }
    }
}
