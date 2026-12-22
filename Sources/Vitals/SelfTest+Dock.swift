import Foundation

/// `Vitals --selftest`, checks for the Dock row (Dock.swift). The counting, the cable and speed words, the power
/// decision and the refresh rate are pure functions fed with made-up registry data here: this Mac can't unplug the dock,
/// and its dock-charging path has never been seen on real hardware.
extension SelfTest {
    static func dockChecks() {
        typealias N = Dock.Node
        // the dock as this Mac's registry shows it (2026-12-22): two USB 2 and two USB 3 hubs, the controller and a
        // Billboard device on the USB 2 side, the network card on the USB 3 side
        func realDock(extra2: [N] = [], extra3: [N] = []) -> [N] {
            [N(vid: 0x2109, pid: 0x2822, children: [
                N(vid: 0x2109, pid: 0x2817, children: [N(vid: 0x291A, pid: 0x010C), N(vid: 0x2109, pid: 0x8817)] + extra2),
                N(vid: 0x291A, pid: 0x210C)]),
             N(vid: 0x2109, pid: 0x0822, children: [
                N(vid: 0x2109, pid: 0x0817, children: [N(vid: 0x0BDA, pid: 0x8153)] + extra3)])]
        }
        let keyboard = N(vid: 0x05AC, pid: 0x024F), disk = N(vid: 0x0781, pid: 0x5581)
        check("dock: an empty dock holds no devices (its own hubs, network card, controller and Billboard devices don't count)",
              Dock.countDevices(realDock()) == 0 && Dock.countDevices([]) == 0)
        check("dock: a keyboard on the USB 2 side and a drive on the USB 3 side are two devices",
              Dock.countDevices(realDock(extra2: [keyboard])) == 1 && Dock.countDevices(realDock(extra2: [keyboard], extra3: [disk])) == 2)
        check("dock: a hub plugged into the dock counts, and so does what is on it",
              Dock.countDevices(realDock(extra3: [N(vid: 0x1A40, pid: 0x0101, children: [keyboard, disk])])) == 3)
        check("dock: its own chips count nowhere in the tree, however deep", Dock.countDevices(realDock(extra3: [N(vid: 0x1A40, pid: 0x0101, children: [N(vid: 0x2109, pid: 0x8817)])])) == 1)
        check("dock: the iPhone on the Mac's other USB-C port never counts (it is not under the dock's controller)",
              Dock.countDevices(realDock()) == 0 && Dock.ownDevices.count == 8 && !Dock.ownDevices.contains(Dock.key(0x05AC, 0x12A8)))

        // the cable: IFM_AVALID 1, IFM_ACTIVE 2; IFM_ETHER 0x20; IFM_FDX 0x100000; sub-types 3, 6, 16, 22
        let fdx: Int32 = 0x0010_0000
        func link(_ status: Int32, _ active: Int32) -> Dock.Link { Dock.link(status: status, active: active) }
        check("dock: 'autoselect (none)' is no cable", link(1, 0x20 | 2) == Dock.Link(up: false, mbps: nil, fullDuplex: nil)
              && link(0, 0) == Dock.Link(up: false, mbps: nil, fullDuplex: nil))
        check("dock: a gigabit link reads 1000 Mb/s, full duplex", link(3, 0x20 | 16 | fdx) == Dock.Link(up: true, mbps: 1000, fullDuplex: true))
        check("dock: a 100 Mb/s link, a 10 Mb/s link and a half-duplex link read as they are",
              link(3, 0x20 | 6 | fdx) == Dock.Link(up: true, mbps: 100, fullDuplex: true) && link(3, 0x20 | 3 | fdx).mbps == 10
              && link(3, 0x20 | 16) == Dock.Link(up: true, mbps: 1000, fullDuplex: false))
        check("dock: 2.5 Gb/s and 10 Gb/s read as they are, a type this table doesn't know is up without a speed, and a link that isn't Ethernet is no cable",
              link(3, 0x20 | 22 | fdx).mbps == 2500 && link(3, 0x20 | 21 | fdx).mbps == 10000
              && link(3, 0x20 | 29 | fdx) == Dock.Link(up: true, mbps: nil, fullDuplex: true) && !link(3, 0x80 | 16).up)
        check("dock: a cable that is plugged in but not carrying a link yet (status valid, not active) is no cable", !link(1, 0x20 | 16).up)

        // power: the winning source against the dock's port
        let usbc1 = (type: 2, number: 1)
        func power(_ w: Dock.Source?, pluggedIn: Bool? = true, port: (type: Int, number: Int)? = usbc1) -> String {
            let p = Dock.power(winner: w, dockPort: port, pluggedIn: pluggedIn)
            return p.source + (p.watts.map { ":\($0)" } ?? "")
        }
        check("dock: today's case, the MagSafe charger winning, is the Mac's own charger (68 W, not through the dock)",
              power(Dock.Source(type: 17, number: 1, milliwatts: 67_800)) == "own")
        check("dock: a source on the dock's own port charges the Mac, and says how many watts (never seen on real hardware: made-up data)",
              power(Dock.Source(type: 2, number: 1, milliwatts: 90_000)) == "dock:90" && power(Dock.Source(type: 2, number: 1, milliwatts: 89_600)) == "dock:90"
              && power(Dock.Source(type: 2, number: 1, milliwatts: nil)) == "dock")
        check("dock: USB-C 3 isn't USB-C 1, and MagSafe 1 isn't USB-C 1", power(Dock.Source(type: 2, number: 3, milliwatts: 60_000)) == "own"
              && power(Dock.Source(type: 17, number: 1, milliwatts: 60_000)) == "own")
        check("dock: on battery nothing charges; no winner and no dock port still read as the own charger when plugged in",
              power(nil, pluggedIn: false) == "battery" && power(nil) == "own" && power(Dock.Source(type: 2, number: 1, milliwatts: 90_000), port: nil) == "own"
              && power(nil, pluggedIn: nil) == "own")

        // the display's refresh rate against its top rate at the same resolution
        check("dock: 143.99 Hz of 144 reads 144 of 144, a 60 Hz mode of a 144 Hz display reads 60 of 144",
              Dock.refresh(current: 143.99, offered: [60, 100, 120, 143.99, 144]) == (144, 144) && Dock.refresh(current: 60, offered: [60, 120, 144]) == (60, 144)
              && Dock.refresh(current: 144, offered: []) == (144, 144))
        check("dock: a display that doesn't say its rate has none; a top rate under the current one can't happen",
              Dock.refresh(current: 0, offered: [60]) == (nil, 60) && Dock.refresh(current: 0, offered: [0]) == (nil, nil) && Dock.refresh(current: 75, offered: [60]) == (75, 75))
        check("dock: the link's words and the monitor's maker code become numbers", Dock.gbps("10 Gbps") == 10 && Dock.gbps("5 Gbps") == 5
              && Dock.gbps("480 Mbps") == 0.48 && Dock.gbps("None") == nil && Dock.gbps(nil) == nil && Dock.gbps("0 Gbps") == nil
              && Dock.edidVendor("ACR") == 1138 && Dock.edidVendor("SAM") == 0x4C2D && Dock.edidVendor("ac") == nil && Dock.edidVendor("A1R") == nil)

        // the snapshot's `dock` object: absent without a dock, the same shape in every made-up state, nothing personal in it
        check("dock: --fake-dock none is no dock, and the other three states each have the whole object",
              Dock.fakeInfo("none") == nil && Dock.fakeStates.dropFirst().allSatisfy { st in
                  guard let j = Dock.fakeInfo(st)?.json() else { return false }
                  return Set(j.keys) == ["vendor", "linkGbps", "display", "ethernet", "power", "usb"]
                      && (j["usb"] as? [String: Any])?["devices"] is Int && (j["power"] as? [String: Any])?["source"] is String
              })
        let busy = Dock.fakeInfo("busy")!.json(), look = Dock.fakeInfo("look")!.json(), today = Dock.fakeInfo("today")!.json()
        func part(_ j: [String: Any], _ a: String, _ b: String) -> Any? { (j[a] as? [String: Any])?[b] }
        check("dock: the made-up states say what the row has to show (today: no cable, own charger, 0 devices, 144 of 144 Hz)",
              part(today, "ethernet", "linkUp") as? Bool == false && part(today, "power", "source") as? String == "own" && part(today, "usb", "devices") as? Int == 0
              && part(today, "display", "hz") as? Int == 144 && part(today, "display", "maxHz") as? Int == 144
              && part(busy, "usb", "devices") as? Int == 3 && part(busy, "power", "source") as? String == "dock" && part(busy, "power", "watts") as? Int == 90
              && part(busy, "ethernet", "mbps") as? Int == 1000 && part(look, "display", "hz") as? Int == 60 && part(look, "ethernet", "mbps") as? Int == 100)
        let text = String(data: AppDelegate.encodeData(["dock": busy]) ?? Data(), encoding: .utf8) ?? ""
        check("dock: the object encodes, and holds no serial number, address or network name",
              text.contains("\"devices\"") && !text.lowercased().contains("serial") && !text.contains("en10") && !text.lowercased().contains("mac"), text)

        // the sampler: nothing in the snapshot without a dock, the object with one
        Dock.fakeState = "none"
        let without = Sampler().sampleNow()
        Dock.fakeState = "busy"
        let with = Sampler().sampleNow()
        Dock.fakeState = nil
        check("dock: a snapshot has no `dock` key without a dock and the object with one", without["dock"] == nil && (with["dock"] as? [String: Any])?["usb"] != nil,
              "without \(without["dock"] != nil), with \((with["dock"] as? [String: Any]) != nil)")

        // this Mac, read-only: whatever the registry says must fit the shape the pages expect
        let real = Dock.shared.info(pluggedIn: nil)
        let cost = { () -> Double in
            let t = DispatchTime.now().uptimeNanoseconds
            for _ in 0..<200 { _ = Dock.shared.section(pluggedIn: true) }
            return Double(DispatchTime.now().uptimeNanoseconds - t) / 200 / 1e6
        }()
        print("INFO  dock on this Mac: \(real == nil ? "not plugged in" : "present; \(real!.usbDevices) devices, display \(real!.display?.name ?? "none"), ethernet \(real!.ethernet.map { $0.link.up ? "link" : "no cable" } ?? "not found"), power \(real!.power.source)"); one reading takes \(String(format: "%.3f", cost)) ms")
        check("dock: this Mac's dock, if one is plugged in, reads sensibly and cheaply (under 2 ms a sample)",
              (real.map { $0.usbDevices >= 0 && $0.usbDevices < 100 && ["own", "dock", "battery"].contains($0.power.source) } ?? true) && cost < 2, "\(cost) ms")

        // the option for the made-up docks
        func problem(_ a: [String]) -> String { Flags.problem(in: ["Vitals"] + a) ?? "" }
        check("args: --fake-dock goes with --dump or --render and needs one of the four states",
              problem(["--dump", "--fake-dock", "busy"]).isEmpty && problem(["--render", "popover", "o.png", "dark", "--fake-dock", "look"]).isEmpty
              && problem(["--fake-dock", "busy"]) == "--fake-dock only goes with --dump or --render"
              && problem(["--dump", "--fake-dock", "plugged"]).hasPrefix("usage: --fake-dock") && problem(["--dump", "--fake-dock"]).hasPrefix("usage: --fake-dock"))
    }
}
