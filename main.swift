import AppKit
import CoreLocation
import CoreWLAN
import ServiceManagement
import SwiftUI

struct Bytes: Codable, Equatable {
    var rx: UInt64 = 0
    var tx: UInt64 = 0
    static func + (a: Bytes, b: Bytes) -> Bytes { Bytes(rx: a.rx + b.rx, tx: a.tx + b.tx) }
}

/// day ("yyyy-MM-dd") -> network name -> bytes
typealias History = [String: [String: Bytes]]

/// 64-bit byte counters of physical interfaces (en*). VPN traffic is already counted here.
func readCounters() -> [String: Bytes] {
    var mib: [Int32] = [CTL_NET, PF_ROUTE, 0, 0, NET_RT_IFLIST2, 0]
    var len = 0
    guard sysctl(&mib, 6, nil, &len, nil, 0) == 0 else { return [:] }
    var buf = [UInt8](repeating: 0, count: len)
    guard sysctl(&mib, 6, &buf, &len, nil, 0) == 0 else { return [:] }
    var result: [String: Bytes] = [:]
    buf.withUnsafeBytes { raw in
        var offset = 0
        while offset + MemoryLayout<if_msghdr>.size <= len {
            let header = raw.loadUnaligned(fromByteOffset: offset, as: if_msghdr.self)
            if header.ifm_msglen == 0 { break }
            if Int32(header.ifm_type) == RTM_IFINFO2 {
                let msg = raw.loadUnaligned(fromByteOffset: offset, as: if_msghdr2.self)
                // the name sits in the sockaddr_dl after the header; if_indextoname is far costlier
                let sdl = offset + MemoryLayout<if_msghdr2>.size
                let iface = String(decoding: raw[(sdl + 8)..<(sdl + 8 + Int(raw[sdl + 5]))], as: UTF8.self)
                if iface.hasPrefix("en") {
                    result[iface] = Bytes(rx: msg.ifm_data.ifi_ibytes, tx: msg.ifm_data.ifi_obytes)
                }
            }
            offset += Int(header.ifm_msglen)
        }
    }
    return result
}

/// macOS hands third-party apps these counters truncated to 32 bits, so subtract modulo 2^32.
/// A jump over 2 GB in one tick means the interface was reset, not real traffic.
func delta(_ old: UInt64, _ new: UInt64) -> UInt64 {
    let d = (new &- old) & 0xFFFF_FFFF
    return d > 1 << 31 ? 0 : d
}

func size(_ n: UInt64) -> String {
    let units = ["KB", "MB", "GB", "TB"]
    var value = Double(n) / 1000
    var i = 0
    while value >= 999.5 && i < units.count - 1 { value /= 1000; i += 1 }
    return String(format: value < 10 && i > 0 ? "%.1f %@" : "%.0f %@", value, units[i])
}

func pair(_ b: Bytes) -> String { "↓ \(size(b.rx))   ↑ \(size(b.tx))" }

let unnamedWiFi = "WiFi (tanpa nama)"

final class App: NSObject, NSApplicationDelegate, CLLocationManagerDelegate {
    let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)  // fixed below
    let window = GlassWindow()
    let model = Model()
    let live = Live()
    let test = SpeedTest()
    let location = CLLocationManager()
    var history: History = [:]
    var last = readCounters()
    var lastTime = ProcessInfo.processInfo.systemUptime
    var speed = Bytes()
    var showingUpload = false
    var ticks = 0

    let dayFormat: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()

    let fileURL: URL = {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("NetMeter")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("usage.json")
    }()

    func applicationDidFinishLaunching(_ n: Notification) {
        load()
        wifi = Self.lookUpWiFi()
        location.delegate = self
        location.requestWhenInUseAuthorization()  // macOS hides SSID without it
        item.button?.target = self
        item.button?.action = #selector(togglePanel)
        let font = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        item.button?.font = font
        // fixed to the widest reading, so neighbouring icons and the panel never shift
        item.length = ceil(("↓999 MB/s" as NSString).size(withAttributes: [.font: font]).width) + 8
        render()
        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in self?.tick() }
        timer.tolerance = 0.1  // lets macOS batch wake-ups
        RunLoop.main.add(timer, forMode: .common)
        // for measuring: --open <seconds> shows the panel, then closes it
        if let i = CommandLine.arguments.firstIndex(of: "--open"), CommandLine.arguments.count > i + 1,
           let seconds = Double(CommandLine.arguments[i + 1]) {
            window.staysOpen = true
            NSApp.setActivationPolicy(.regular)  // screenshot tools skip menu bar apps
            window.level = .floating
            if CommandLine.arguments.contains("--testing") { test.start(network: currentWiFi) }
            let log = FrameLog()
            let path = CommandLine.arguments.firstIndex(of: "--frames").map { CommandLine.arguments[$0 + 1] }
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
                self.togglePanel()
                if path != nil, let view = self.window.contentView {
                    log.start(on: view)
                    // same transitions as the buttons, without a clicking tool disturbing the timing
                    let steps: [(String, Period?)] = [("tab bulan", .month), ("tab semua", .all), ("tab hari", .today),
                                                      ("ke tes", nil), ("kembali", nil)]
                    for (i, step) in steps.enumerated() {
                        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5 + Double(i) * 1.7) {
                            log.mark(step.0)
                            NotificationCenter.default.post(name: .benchStep, object: step.1)
                        }
                    }
                }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 1 + seconds) {
                if let path { log.finish(self.window.contentView, to: path) }
                self.window.dismiss()
                self.window.staysOpen = false
            }
        }
    }

    func applicationWillTerminate(_ n: Notification) { test.cancel(); save() }

    func load() {
        guard let data = try? Data(contentsOf: fileURL) else { return }
        if let h = try? JSONDecoder().decode(History.self, from: data) {
            history = h
        } else {
            // keep the unreadable file instead of overwriting it
            try? FileManager.default.moveItem(at: fileURL, to: fileURL.appendingPathExtension("bad-\(Int(Date().timeIntervalSince1970))"))
        }
    }

    func save() {
        if let data = try? JSONEncoder().encode(history) { try? data.write(to: fileURL, options: .atomic) }
    }

    // Wi-Fi lookups go through another process and can block for tens of ms,
    // so they run off the main thread and only their latest answer is used here.
    lazy var wifiInterface = CWWiFiClient.shared().interface()?.interfaceName
    var wifi = (name: String?.none, connected: false)
    let wifiQueue = DispatchQueue(label: "wifi", qos: .utility)

    var currentWiFi: String { wifi.name ?? unnamedWiFi }

    static func lookUpWiFi() -> (name: String?, connected: Bool) {
        let interface = CWWiFiClient.shared().interface()
        return (interface?.ssid(), interface?.serviceActive() ?? false)
    }

    func updateWiFi() {
        wifiQueue.async {
            let found = Self.lookUpWiFi()
            DispatchQueue.main.async { self.wifi = found }
        }
    }

    func updateLoginStatus() {
        wifiQueue.async {
            let on = SMAppService.mainApp.status == .enabled
            DispatchQueue.main.async { if self.model.openAtLogin != on { self.model.openAtLogin = on } }
        }
    }

    func tick() {
        let now = readCounters()
        let time = ProcessInfo.processInfo.systemUptime
        let elapsed = max(time - lastTime, 0.1)
        let day = dayFormat.string(from: Date())
        var total = Bytes()
        for (iface, cur) in now {
            guard let old = last[iface] else { continue }
            let d = Bytes(rx: delta(old.rx, cur.rx), tx: delta(old.tx, cur.tx))
            if d.rx == 0 && d.tx == 0 { continue }
            total = total + d
            let name = iface == wifiInterface ? currentWiFi : "Ethernet/USB"
            history[day, default: [:]][name] = (history[day]?[name] ?? Bytes()) + d
        }
        last = now
        lastTime = time
        speed = Bytes(rx: UInt64(Double(total.rx) / elapsed), tx: UInt64(Double(total.tx) / elapsed))
        render()
        if window.isShown {
            if live.speed != speed { live.speed = speed }
            refresh()
        }
        ticks += 1
        if ticks % 3 == 0 { updateWiFi() }
        if ticks % 15 == 0 { save() }
    }

    /// One slot: show whichever direction is busier. 20% margin stops flicker.
    func render() {
        if showingUpload {
            if Double(speed.rx) > Double(speed.tx) * 1.2 { showingUpload = false }
        } else if Double(speed.tx) > Double(speed.rx) * 1.2 && speed.tx > 5_000 {
            showingUpload = true
        }
        let title = "\(showingUpload ? "↑" : "↓")\(size(showingUpload ? speed.tx : speed.rx))/s"
        if item.button?.title != title { item.button?.title = title }
    }

    /// What the panel would print; the panel is redrawn only when this changes.
    func summary(_ h: History) -> String {
        h.sorted { $0.key < $1.key }.map { day, nets in
            day + nets.sorted { $0.key < $1.key }.map { "\($0.key)\(size($0.value.rx))\(size($0.value.tx))" }.joined()
        }.joined()
    }

    func refresh() {
        if summary(model.history) != summary(history) { model.history = history }
        live.speed = speed
        let network = wifi.connected ? currentWiFi : "WiFi"
        // the permission status arrives late after launch, so trust whether the name is readable
        let needsLocation = wifi.connected && wifi.name == nil
        if model.connected != wifi.connected { model.connected = wifi.connected }
        if model.network != network { model.network = network }
        if model.needsLocation != needsLocation { model.needsLocation = needsLocation }
    }

    func makePanel(_ period: Period = .today) -> Panel {
        Panel(model: model, live: live, test: test,
              toggleLogin: { [weak self] in self?.toggleLogin(); self?.updateLoginStatus() },
              openLocation: { [weak self] in self?.openLocationSettings() },
              quit: { NSApp.terminate(nil) },
              period: period,
              showTest: test.running || CommandLine.arguments.contains("--testpage"))
    }

    @objc func togglePanel() {
        guard let button = item.button else { return }
        if window.isShown { return window.dismiss() }
        if window.justClosed { return }
        refresh()
        updateLoginStatus()
        window.present(makePanel(), under: button)
    }

    /// Draws the panel to a PNG without needing screen-recording permission.
    func snapshot(to path: String, dark: Bool, period: Period) {
        load()
        wifi = Self.lookUpWiFi()
        refresh()
        let host = NSHostingView(rootView: makePanel(period).background(Color(nsColor: .windowBackgroundColor)))
        host.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        host.frame = NSRect(origin: .zero, size: host.fittingSize)
        let window = NSWindow(contentRect: host.frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.contentView = host
        RunLoop.main.run(until: Date().addingTimeInterval(test.running ? 5 : 1))
        guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return }
        host.cacheDisplay(in: host.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
    }

    @objc func quit() { NSApp.terminate(nil) }

    @objc func openLocationSettings() {
        location.requestWhenInUseAuthorization()
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_LocationServices")!)
    }

    @objc func toggleLogin() {
        do {
            if SMAppService.mainApp.status == .enabled { try SMAppService.mainApp.unregister() }
            else { try SMAppService.mainApp.register() }
        } catch {
            let alert = NSAlert()
            alert.messageText = "Gagal mengubah \"Buka saat login\""
            alert.informativeText = error.localizedDescription
            alert.runModal()
        }
    }
}

if CommandLine.arguments.contains("--selftest") {
    precondition(delta(100, 350) == 250)
    precondition(delta(0xFFFF_FF00, 0x100) == 512)  // wrap
    precondition(delta(3_000_000, 1_000) == 0)      // reset
    precondition(size(2_400_000) == "2.4 MB")
    for unit in SpeedUnit.allCases {
        precondition(Speedometer.position(0, unit.marks) == 0 && Speedometer.position(5000, unit.marks) == 1)
    }
    precondition(Speedometer.position(7.5, SpeedUnit.megabits.marks) == 1.5 / 8)  // halfway between two marks
    precondition(SpeedUnit.megabits.text(18_000_000) == "18" && SpeedUnit.megabytes.text(18_000_000) == "2.2")
    print("selftest OK")
    exit(0)
}

if CommandLine.arguments.contains("--counters") {
    for (name, b) in readCounters().sorted(by: { $0.key < $1.key }) { print(name, b.rx, b.tx) }
    exit(0)
}

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let delegate = App()
if CommandLine.arguments.contains("--speedtest") {
    delegate.test.start(network: App.lookUpWiFi().name ?? unnamedWiFi)
    while delegate.test.running { RunLoop.main.run(until: Date().addingTimeInterval(0.2)) }
    print(delegate.test.failed ? "gagal" : "\(delegate.test.result!)")
    exit(delegate.test.failed ? 1 : 0)
}
if let i = CommandLine.arguments.firstIndex(of: "--snapshot"), CommandLine.arguments.count > i + 1 {
    if CommandLine.arguments.contains("--testing") { delegate.test.start(network: "") }
    delegate.snapshot(to: CommandLine.arguments[i + 1], dark: !CommandLine.arguments.contains("--light"),
                      period: CommandLine.arguments.contains("--month") ? .month : .today)
    delegate.test.cancel()
    exit(0)
}
app.delegate = delegate
app.run()
