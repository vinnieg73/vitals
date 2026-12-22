import CoreGraphics
import Darwin
import Foundation
import IOKit

/// The "Dock" row: the Anker desktop USB-C hub (USB 291A:010C, the controller chip `A210C`), while it is plugged in.
///
/// Read-only, always. Everything comes from the IOKit registry, CoreGraphics and one `SIOCGIFMEDIA` question to the
/// dock's own network interface. This file never opens the dock's serial port, never talks to AnkerDockManager and
/// never writes to a USB device: on this dock one look-alike serial command starts a firmware transfer.
///
/// Plugging and unplugging is an event (`IOServiceAddMatchingNotification`), not a poll: with the dock gone nothing is
/// kept and nothing is read, and a USB event with no dock costs one registry lookup. With the dock in, the registry
/// is walked once per USB event (a burst of them is folded into one walk), the display modes once per display
/// change (`CGDisplayRegisterReconfigurationCallback`), and every sample only asks the dock's network card
/// whether it has a cable and which power source won.
final class Dock: @unchecked Sendable {
    static let shared = Dock()

    static let vendorID = 0x291A, productID = 0x010C
    static func key(_ vid: Int, _ pid: Int) -> Int { vid << 16 | pid }
    /// The dock's own chips. Two USB 2 hubs and two USB 3 hubs, the Realtek network card, its controller and two
    /// "Billboard" devices (what a dock shows a Mac that can't use an alternate mode). Everything else under the
    /// dock's USB controller is something somebody plugged in. macOS's "Removable" flag is no use for telling them
    /// apart (it is wrong for hubs), so this is a fixed list.
    static let ownDevices: Set<Int> = [
        key(0x2109, 0x0822), key(0x2109, 0x0817), key(0x2109, 0x2822), key(0x2109, 0x2817),
        key(0x0BDA, 0x8153),
        key(0x291A, 0x010C),
        key(0x2109, 0x8817), key(0x291A, 0x210C),
    ]
    static let ethernetChip = key(0x0BDA, 0x8153)

    // MARK: the pieces the checks can feed with made-up data

    /// A USB device and what is plugged into it (a hub's ports), from the registry's IOUSB plane.
    struct Node {
        var vid: Int, pid: Int
        var children: [Node] = []
    }

    /// How many devices someone plugged into the dock: everything below its controller that is not one of the dock's
    /// own chips. Hubs somebody added below the dock count, and so do the devices on them.
    static func countDevices(_ roots: [Node]) -> Int {
        roots.reduce(0) { $0 + (ownDevices.contains(key($1.vid, $1.pid)) ? 0 : 1) + countDevices($1.children) }
    }

    struct Link: Equatable {
        var up: Bool
        var mbps: Int?
        var fullDuplex: Bool?
    }

    /// What a network interface's media words say (`ifm_status`, `ifm_active` from SIOCGIFMEDIA). "autoselect
    /// (none)", a cable that isn't there, is not up. The speed comes from the Ethernet sub-type; a type this table
    /// doesn't know is up with no speed rather than a wrong one.
    static func link(status: Int32, active: Int32) -> Link {
        let valid = status & 0x1 != 0, working = status & 0x2 != 0   // IFM_AVALID, IFM_ACTIVE
        guard valid, working, active & 0xE0 == 0x20 else { return Link(up: false, mbps: nil, fullDuplex: nil) }   // IFM_ETHER
        let mbps: Int?
        switch active & 0x1F {   // IFM_TMASK_COMPAT
        case 3, 12, 13: mbps = 10                    // 10baseT, 10baseSTP, 10baseFL
        case 6, 7, 8, 9, 10: mbps = 100              // 100baseTX, FX, T4, VG, T2
        case 11, 14, 15, 16: mbps = 1000             // 1000baseSX, LX, CX, T
        case 22: mbps = 2500
        case 23: mbps = 5000
        case 18, 19, 20, 21: mbps = 10000
        default: mbps = nil
        }
        return Link(up: true, mbps: mbps, fullDuplex: active & 0x0010_0000 != 0)   // IFM_FDX
    }

    /// The Mac's pick of power source against the dock's port. Only a source on the dock's own port counts as "the dock
    /// is charging the Mac" (the type and the number must both match: MagSafe 1 is not USB-C 1).
    struct Source: Equatable {
        var type: Int, number: Int
        var milliwatts: Int?
    }
    static func power(winner: Source?, dockPort: (type: Int, number: Int)?, pluggedIn: Bool?) -> (source: String, watts: Int?) {
        if let w = winner, let d = dockPort, w.type == d.type, w.number == d.number {
            return ("dock", w.milliwatts.map { Int((Double($0) / 1000).rounded()) })
        }
        return pluggedIn == false ? ("battery", nil) : ("own", nil)
    }

    /// The fastest refresh rate a display offers at the resolution it is running (rounded: a 144 Hz mode reports
    /// 143.99), and the current one. 0 means the display doesn't say.
    static func refresh(current: Double, offered: [Double]) -> (hz: Int?, maxHz: Int?) {
        func whole(_ v: Double) -> Int? { v.isFinite && v >= 1 ? Int(v.rounded()) : nil }
        let hz = whole(current)
        let top = offered.compactMap(whole).max()
        return (hz, [hz, top].compactMap { $0 }.max())
    }

    /// "10 Gbps" as a number of gigabits (5, 10, 20, 0.48 for "480 Mbps"); nil when it doesn't say.
    static func gbps(_ text: String?) -> Double? {
        guard let text else { return nil }
        let parts = text.split(separator: " ")
        guard parts.count >= 2, let n = Double(parts[0]), n > 0 else { return nil }
        switch parts[1].lowercased() {
        case "gbps": return n
        case "mbps": return n / 1000
        default: return nil
        }
    }

    /// The three letters an EDID's manufacturer code spells ("ACR") as the number CoreGraphics calls the vendor.
    static func edidVendor(_ code: String?) -> Int? {
        guard let u = code?.uppercased().unicodeScalars, u.count == 3 else { return nil }
        let v = u.map { Int($0.value) - 64 }
        guard v.allSatisfy({ (1...26).contains($0) }) else { return nil }
        return v[0] << 10 | v[1] << 5 | v[2]
    }

    struct DisplayInfo {
        var name: String
        var width: Int, height: Int
        var hz: Int?, maxHz: Int?
        var onDock: Bool
    }
    struct EthernetInfo {
        var link: Link
        var maker: String?
    }
    /// Everything the Dock row shows, as one value. `json()` is the snapshot's `dock` object (DATA.md).
    struct Info {
        var vendor: String?
        var linkGbps: Double?
        var display: DisplayInfo?
        var ethernet: EthernetInfo?
        var power: (source: String, watts: Int?)
        var usbDevices: Int

        func json() -> [String: Any] {
            var disp: Any = NSNull()
            if let d = display {
                disp = ["name": d.name, "width": d.width, "height": d.height, "hz": d.hz ?? NSNull(), "maxHz": d.maxHz ?? NSNull(),
                        "onDock": d.onDock] as [String: Any]
            }
            var eth: Any = NSNull()
            if let e = ethernet {
                eth = ["linkUp": e.link.up, "mbps": e.link.mbps ?? NSNull(), "fullDuplex": e.link.fullDuplex ?? NSNull(),
                       "maker": e.maker ?? NSNull()] as [String: Any]
            }
            return ["vendor": vendor ?? NSNull(), "linkGbps": linkGbps ?? NSNull(), "display": disp, "ethernet": eth,
                    "power": ["source": power.source, "watts": power.watts ?? NSNull()] as [String: Any],
                    "usb": ["devices": usbDevices]]
        }
    }

    /// The made-up docks of `--fake-dock <state>`: "today" is what this dock shows with nothing plugged into it
    /// (2026-12-22), "busy" a dock with three devices, a gigabit cable and the dock charging the Mac, "look" one with
    /// the display under its top rate and a cable that links at 100 Mb/s. "none" is a Mac with no dock.
    static let fakeStates = ["none", "today", "busy", "look"]
    static func fakeInfo(_ state: String) -> Info? {
        func display(_ hz: Int) -> DisplayInfo { DisplayInfo(name: "KG271U N3", width: 2560, height: 1440, hz: hz, maxHz: 144, onDock: true) }
        func eth(_ up: Bool, _ mbps: Int?) -> EthernetInfo { EthernetInfo(link: Link(up: up, mbps: mbps, fullDuplex: up ? true : nil), maker: "Realtek") }
        switch state {
        case "today": return Info(vendor: "Anker", linkGbps: 10, display: display(144), ethernet: eth(false, nil), power: ("own", nil), usbDevices: 0)
        case "busy": return Info(vendor: "Anker", linkGbps: 10, display: display(144), ethernet: eth(true, 1000), power: ("dock", 90), usbDevices: 3)
        case "look": return Info(vendor: "Anker", linkGbps: 10, display: display(60), ethernet: eth(true, 100), power: ("own", nil), usbDevices: 1)
        default: return nil
        }
    }
    /// Set once at start-up by `--fake-dock`, before any sampling. nil: the real dock.
    nonisolated(unsafe) static var fakeState: String?

    // MARK: the live dock

    /// What one walk of the registry found. Kept only while the dock is plugged in.
    private struct Facts {
        var vendor: String?
        var linkGbps: Double?
        var port: (type: Int, number: Int)?
        var usbDevices = 0
        var ethernetBSD: String?
        var display: DisplayInfo?
    }

    private let queue = DispatchQueue(label: "vitals.dock", qos: .utility)
    private let lock = NSLock()
    private var facts: Facts?                 // lock: nil = no dock
    private var displayDirty = false          // lock
    private var notifyPort: IONotificationPortRef?   // queue
    private var iterators: [io_iterator_t] = []      // queue
    private var scanPending = false           // queue
    private var watchingDisplays = false      // queue

    private init() {
        queue.sync { arm(); rescan() }
    }

    /// First-match and terminated notifications for the dock itself (it comes and goes) and for any USB device (what is
    /// plugged into it comes and goes). Each one is drained at once, which also arms it for the next.
    private func arm() {
        guard let np = IONotificationPortCreate(kIOMainPortDefault) else { return }
        notifyPort = np
        IONotificationPortSetDispatchQueue(np, queue)
        let callback: IOServiceMatchingCallback = { refcon, iterator in
            guard let refcon else { return }
            let me = Unmanaged<Dock>.fromOpaque(refcon).takeUnretainedValue()
            while case let obj = IOIteratorNext(iterator), obj != 0 { IOObjectRelease(obj) }
            me.schedule()
        }
        let me = Unmanaged.passUnretained(self).toOpaque()
        for (kind, dockOnly) in [(kIOFirstMatchNotification, true), (kIOTerminatedNotification, true),
                                 (kIOFirstMatchNotification, false), (kIOTerminatedNotification, false)] {
            var it: io_iterator_t = 0
            guard IOServiceAddMatchingNotification(np, kind, Self.matching(dockOnly: dockOnly), callback, me, &it) == KERN_SUCCESS else { continue }
            iterators.append(it)
            while case let obj = IOIteratorNext(it), obj != 0 { IOObjectRelease(obj) }
        }
    }

    private static func matching(dockOnly: Bool) -> CFDictionary {
        let d = IOServiceMatching("IOUSBHostDevice") as NSMutableDictionary
        if dockOnly { d["idVendor"] = vendorID; d["idProduct"] = productID }
        return d as CFDictionary
    }

    /// A burst of USB events (a dock coming in announces a dozen devices) becomes one walk, a moment later.
    private func schedule() {
        guard !scanPending else { return }
        scanPending = true
        queue.asyncAfter(deadline: .now() + 0.4) { [self] in scanPending = false; rescan() }
    }

    private func rescan() {
        let dock = IOServiceGetMatchingService(kIOMainPortDefault, Self.matching(dockOnly: true))
        guard dock != 0 else {
            lock.lock(); facts = nil; displayDirty = false; lock.unlock()
            watchDisplays(false)
            return
        }
        defer { IOObjectRelease(dock) }
        let f = Self.read(dock: dock)
        lock.lock(); facts = f; displayDirty = false; lock.unlock()
        watchDisplays(true)
    }

    /// Display changes only matter with a dock in; the callback only raises a flag.
    private func watchDisplays(_ on: Bool) {
        guard on != watchingDisplays else { return }
        watchingDisplays = on
        let me = Unmanaged.passUnretained(self).toOpaque()
        let cb: CGDisplayReconfigurationCallBack = { _, flags, refcon in
            guard let refcon, !flags.contains(.beginConfigurationFlag) else { return }
            let me = Unmanaged<Dock>.fromOpaque(refcon).takeUnretainedValue()
            me.lock.lock(); me.displayDirty = true; me.lock.unlock()
        }
        if on { CGDisplayRegisterReconfigurationCallback(cb, me) } else { CGDisplayRemoveReconfigurationCallback(cb, me) }
    }

    /// What the sample's `dock` object holds right now, or nil with no dock. `pluggedIn`: whether the Mac is on a charger.
    func section(pluggedIn: Bool?) -> [String: Any]? { info(pluggedIn: pluggedIn)?.json() }

    func info(pluggedIn: Bool?) -> Info? {
        if let state = Self.fakeState { return Self.fakeInfo(state) }
        lock.lock()
        var f = facts
        let redo = displayDirty
        lock.unlock()
        guard f != nil else { return nil }
        if redo {
            // a display was plugged, unplugged or changed its mode: read the modes again, once
            f!.display = Self.readDisplay(dockPort: f!.port)
            lock.lock(); facts?.display = f!.display; displayDirty = false; lock.unlock()
        }
        let eth: EthernetInfo? = f!.ethernetBSD.map { EthernetInfo(link: Self.media($0), maker: "Realtek") }
        return Info(vendor: f!.vendor, linkGbps: f!.linkGbps, display: f!.display, ethernet: eth,
                    power: Self.power(winner: Self.winningSource(), dockPort: f!.port, pluggedIn: pluggedIn),
                    usbDevices: f!.usbDevices)
    }

    // MARK: registry reads (each only on a USB event, or per sample for the two small ones)

    private static func read(dock: io_service_t) -> Facts {
        var f = Facts()
        guard let top = topOfTree(above: dock) else { return f }
        let controller = top.controller
        defer { IOObjectRelease(controller) }
        let port = IORegistryEntryFromPath(kIOMainPortDefault, top.path)
        if port != 0 {
            defer { IOObjectRelease(port) }
            if let type = Registry.property(port, "PortType") as? Int, let number = Registry.property(port, "PortNumber") as? Int {
                f.port = (type, number)
            }
            eachChild(of: port, plane: kIOServicePlane) { child in
                if IOObjectConformsTo(child, "IOPortTransportStateUSB3") != 0, Registry.property(child, "Active") as? Bool == true {
                    f.linkGbps = gbps(Registry.property(child, "DataRateDescription") as? String)
                    f.vendor = Registry.property(child, "Manufacturer") as? String
                }
            }
        }
        var bsd: String?
        let tree = nodes(of: controller) { entry, vid, pid in
            if key(vid, pid) == ethernetChip, bsd == nil {
                bsd = IORegistryEntrySearchCFProperty(entry, kIOServicePlane, "BSD Name" as CFString, kCFAllocatorDefault,
                                                       IOOptionBits(kIORegistryIterateRecursively)) as? String
            }
        }
        f.usbDevices = countDevices(tree)
        f.ethernetBSD = bsd
        f.display = readDisplay(dockPort: f.port)
        return f
    }

    /// The dock's place at the top of its USB tree: the controller's port node that holds it (it names the USB-C port in
    /// `UsbIOPort`), and the controller above that (one per USB-C port, with a port for USB 2 and one for USB 3).
    private static func topOfTree(above entry: io_registry_entry_t) -> (path: String, controller: io_registry_entry_t)? {
        var cur = entry
        IOObjectRetain(cur)
        for _ in 0..<24 {
            var parent: io_registry_entry_t = 0
            let ok = IORegistryEntryGetParentEntry(cur, kIOServicePlane, &parent) == KERN_SUCCESS
            IOObjectRelease(cur)
            guard ok else { return nil }
            if let path = Registry.property(parent, "UsbIOPort") as? String {
                var controller: io_registry_entry_t = 0
                defer { IOObjectRelease(parent) }
                return IORegistryEntryGetParentEntry(parent, kIOServicePlane, &controller) == KERN_SUCCESS ? (path, controller) : nil
            }
            cur = parent
        }
        IOObjectRelease(cur)
        return nil
    }

    private static func eachChild(of entry: io_registry_entry_t, plane: String, _ body: (io_registry_entry_t) -> Void) {
        var iter: io_iterator_t = 0
        guard IORegistryEntryGetChildIterator(entry, plane, &iter) == KERN_SUCCESS else { return }
        defer { IOObjectRelease(iter) }
        while case let child = IOIteratorNext(iter), child != 0 {
            body(child)
            IOObjectRelease(child)
        }
    }

    /// The devices below `entry` in the IOUSB plane, with what is plugged into each. `visit` sees every one.
    private static func nodes(of entry: io_registry_entry_t, depth: Int = 0, visit: (io_registry_entry_t, Int, Int) -> Void) -> [Node] {
        guard depth < 12 else { return [] }
        var out: [Node] = []
        eachChild(of: entry, plane: "IOUSB") { child in
            guard let vid = Registry.property(child, "idVendor") as? Int, let pid = Registry.property(child, "idProduct") as? Int else { return }
            visit(child, vid, pid)
            out.append(Node(vid: vid, pid: pid, children: nodes(of: child, depth: depth + 1, visit: visit)))
        }
        return out
    }

    /// Which port charges the Mac: the power source the Mac picked (the registry marks it with a
    /// `WinningPowerSourceOption`), and the port it sits on.
    private static func winningSource() -> Source? {
        var found: Source?
        Registry.forEach("IOPortFeaturePowerSource") { obj in
            guard found == nil, let win = Registry.property(obj, "WinningPowerSourceOption") as? [String: Any],
                  let type = Registry.property(obj, "ParentPortType") as? Int, let number = Registry.property(obj, "ParentPortNumber") as? Int else { return }
            found = Source(type: type, number: number, milliwatts: win["Max Power (mW)"] as? Int)
        }
        return found
    }

    /// Link state and speed of a network interface: one question to the kernel (SIOCGIFMEDIA), no process started.
    /// `struct ifmediareq` is 44 bytes: name[16], current, mask, status, active, count, and a pointer's room.
    private static func media(_ bsd: String) -> Link {
        let none = Link(up: false, mbps: nil, fullDuplex: nil)
        let fd = socket(AF_INET, SOCK_DGRAM, 0)
        guard fd >= 0 else { return none }
        defer { close(fd) }
        var req = [UInt8](repeating: 0, count: 44)
        for (i, b) in bsd.utf8.prefix(15).enumerated() { req[i] = b }
        let request: UInt = 0xC000_0000 | (44 << 16) | (UInt(UInt8(ascii: "i")) << 8) | 56   // _IOWR('i', 56, struct ifmediareq)
        guard ioctl(fd, request, &req) == 0 else { return none }
        let (status, active) = req.withUnsafeBytes { ($0.loadUnaligned(fromByteOffset: 24, as: Int32.self), $0.loadUnaligned(fromByteOffset: 28, as: Int32.self)) }
        return link(status: status, active: active)
    }

    // MARK: the display

    /// The external display the dock drives. The dock's DisplayPort transport (in the registry, under the dock's port)
    /// says which monitor is on it, by its EDID vendor and model, and gives its name; CoreGraphics gives the mode. If a
    /// display can't be tied to the dock this way, the first external one is shown and `onDock` is false.
    private static func readDisplay(dockPort: (type: Int, number: Int)?) -> DisplayInfo? {
        struct Wire { var name: String?, vendor: Int?, model: Int?, onDock: Bool }
        var wires: [Wire] = []
        Registry.forEach("IOPortTransportStateDisplayPort") { obj in
            guard Registry.property(obj, "Active") as? Bool == true else { return }
            let t = Registry.property(obj, "ParentPortType") as? Int, n = Registry.property(obj, "ParentPortNumber") as? Int
            wires.append(Wire(name: Registry.property(obj, "ProductName") as? String, vendor: edidVendor(Registry.property(obj, "ManufacturerName") as? String),
                              model: Registry.property(obj, "ProductID") as? Int, onDock: dockPort != nil && t == dockPort?.type && n == dockPort?.number))
        }
        var ids = [CGDirectDisplayID](repeating: 0, count: 16)
        var count: UInt32 = 0
        guard CGGetOnlineDisplayList(16, &ids, &count) == .success else { return nil }
        let external = ids.prefix(Int(count)).filter { CGDisplayIsBuiltin($0) == 0 }
        func wire(_ id: CGDirectDisplayID) -> Wire? {
            wires.first { $0.vendor == Int(CGDisplayVendorNumber(id)) && $0.model == Int(CGDisplayModelNumber(id)) }
        }
        guard let id = external.first(where: { wire($0)?.onDock == true }) ?? external.first,
              let mode = CGDisplayCopyDisplayMode(id) else { return nil }
        let offered = (CGDisplayCopyAllDisplayModes(id, nil) as? [CGDisplayMode] ?? [])
            .filter { $0.pixelWidth == mode.pixelWidth && $0.pixelHeight == mode.pixelHeight && $0.isUsableForDesktopGUI() }
            .map(\.refreshRate)
        let r = refresh(current: mode.refreshRate, offered: offered)
        let w = wire(id)
        return DisplayInfo(name: w?.name ?? "Display", width: mode.pixelWidth, height: mode.pixelHeight, hz: r.hz, maxHz: r.maxHz, onDock: w?.onDock == true)
    }
}
