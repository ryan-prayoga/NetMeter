import SwiftUI

struct TestResult: Codable {
    var down: Double   // bits per second
    var up: Double
    var ping: Double   // ms
    var network: String
    var date: Date
}

/// Runs macOS's own `networkQuality` tool, which measures against Apple's servers.
/// Download and upload are separate runs, so the current phase is always known.
final class SpeedTest: ObservableObject {
    enum Phase { case idle, download, upload }

    @Published private(set) var phase = Phase.idle
    /// Bits per second right now, read from the interface counters.
    @Published private(set) var live = 0.0
    /// Download figure of the running test, once its phase is over.
    @Published private(set) var pendingDown: Double?
    @Published private(set) var result: TestResult?
    @Published private(set) var failed = false

    private var process: Process?
    private var cancelled = false
    private var timer: Timer?
    private var last = (bytes: [String: Bytes](), time: 0.0)

    var running: Bool { phase != .idle }

    init() {
        if let data = UserDefaults.standard.data(forKey: "lastTest") {
            result = try? JSONDecoder().decode(TestResult.self, from: data)
        }
    }

    func start(network: String) {
        guard !running else { return }
        cancelled = false
        failed = false
        pendingDown = nil
        run(.download) { [weak self] json in
            guard let self else { return }
            guard let down = json["dl_throughput"] as? Double, down > 0 else { return self.end(failed: true) }
            self.pendingDown = down
            self.run(.upload) { json in
                guard let up = json["ul_throughput"] as? Double, up > 0 else { return self.end(failed: true) }
                let new = TestResult(down: down, up: up, ping: json["base_rtt"] as? Double ?? 0, network: network, date: Date())
                self.result = new
                UserDefaults.standard.set(try? JSONEncoder().encode(new), forKey: "lastTest")
                self.end(failed: false)
            }
        }
    }

    func cancel() {
        guard running else { return }
        cancelled = true
        process?.terminate()
        end(failed: false)
    }

    private func end(failed: Bool) {
        timer?.invalidate()
        timer = nil
        process = nil
        live = 0
        pendingDown = nil
        self.failed = failed
        phase = .idle
    }

    private func run(_ phase: Phase, done: @escaping ([String: Any]) -> Void) {
        let task = Process()
        let output = Pipe()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/networkQuality")
        // -u skips upload, -d skips download
        task.arguments = ["-c", phase == .download ? "-u" : "-d", "-M", "8"]
        task.standardOutput = output
        task.standardError = FileHandle.nullDevice
        do { try task.run() } catch { return end(failed: true) }
        process = task
        self.phase = phase
        live = 0
        last = (readCounters(), ProcessInfo.processInfo.systemUptime)
        if timer == nil {
            let t = Timer(timeInterval: 0.25, repeats: true) { [weak self] _ in self?.sample() }
            RunLoop.main.add(t, forMode: .common)
            timer = t
        }
        DispatchQueue.global(qos: .utility).async {
            let data = output.fileHandleForReading.readDataToEndOfFile()
            task.waitUntilExit()
            DispatchQueue.main.async {
                // a cancelled run must not touch a test started after it
                guard self.process === task, !self.cancelled else { return }
                done((try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:])
            }
        }
    }

    private func sample() {
        let now = readCounters()
        let time = ProcessInfo.processInfo.systemUptime
        var bytes: UInt64 = 0
        for (name, cur) in now {
            guard let old = last.bytes[name] else { continue }
            bytes += phase == .download ? delta(old.rx, cur.rx) : delta(old.tx, cur.tx)
        }
        let bits = Double(bytes) * 8 / max(time - last.time, 0.05)
        last = (now, time)
        live = live * 0.6 + bits * 0.4  // steadies the needle
    }
}

/// Internet plans are sold in Mbps; downloads show MB/s. 8 Mbps = 1 MB/s.
enum SpeedUnit: String, CaseIterable {
    case megabits = "Mbps", megabytes = "MB/s"

    func value(_ bits: Double) -> Double { bits / (self == .megabits ? 1_000_000 : 8_000_000) }
    func text(_ bits: Double) -> String {
        let v = value(bits)
        return String(format: v < 10 ? "%.1f" : "%.0f", v)
    }
    /// Both dials end at 1 gigabit.
    var marks: [Double] {
        self == .megabits ? [0, 5, 10, 25, 50, 100, 250, 500, 1000] : [0, 0.5, 1, 2.5, 5, 10, 25, 50, 125]
    }
}

/// Dial with evenly spaced marks, so slow and fast connections both use the whole range.
struct Speedometer: View {
    let value: Double
    let unit: SpeedUnit
    let color: Color

    /// 0...1 along the dial.
    static func position(_ value: Double, _ marks: [Double]) -> Double {
        let v = min(max(value, 0), marks.last!)
        let i = min(marks.lastIndex { $0 <= v }!, marks.count - 2)
        return (Double(i) + (v - marks[i]) / (marks[i + 1] - marks[i])) / Double(marks.count - 1)
    }

    // the dial spans 270°, starting at the lower left
    private func angle(_ p: Double) -> Double { -135 + 270 * p }

    var body: some View {
        let marks = unit.marks
        let p = Self.position(value, marks)
        ZStack {
            Circle().trim(from: 0, to: 0.75)
                .stroke(Color.primary.opacity(0.1), style: StrokeStyle(lineWidth: 14, lineCap: .round))
                .rotationEffect(.degrees(135))
            Circle().trim(from: 0, to: 0.75 * p)
                .stroke(color.gradient, style: StrokeStyle(lineWidth: 14, lineCap: .round))
                .rotationEffect(.degrees(135))
                .opacity(p > 0.002 ? 1 : 0)
            ForEach(Array(marks.enumerated()), id: \.offset) { i, mark in
                let a = angle(Double(i) / Double(marks.count - 1)) * .pi / 180
                Text(String(format: "%g", mark))
                    .font(.system(size: 11, weight: .medium, design: .rounded))
                    .foregroundStyle(value >= mark && value > 0 ? .primary : .secondary)
                    .offset(x: sin(a) * 82, y: -cos(a) * 82)
            }
            // needle: drawn pointing up from the centre, then turned
            Capsule()
                .fill(color.gradient)
                .frame(width: 5, height: 58)
                .offset(y: -29)
                .rotationEffect(.degrees(angle(p)))
            Circle().fill(Color.primary).frame(width: 14, height: 14)
        }
        .padding(7)
        .frame(width: 230, height: 230)
        .accessibilityElement()
        .accessibilityLabel("Speedometer")
        .accessibilityValue("\(String(format: "%.1f", value)) \(unit.rawValue)")
    }
}

struct SpeedTestPage: View {
    @ObservedObject var test: SpeedTest
    let network: String
    let connected: Bool
    let glass: Namespace.ID
    let back: () -> Void
    @AppStorage("speedUnit") private var unit = SpeedUnit.megabits
    @Namespace private var unitSpace
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var shown: Double { test.running ? test.live : 0 }
    /// The finished result, or nil while the dial should be on screen.
    private var finished: TestResult? { test.running || test.failed ? nil : test.result }
    private var color: Color { test.phase == .upload ? .green : .blue }

    var body: some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                Button(action: back) {
                    Image(systemName: "chevron.left").glassCircle("left", glass)
                }
                .buttonStyle(Press())
                .accessibilityLabel("Kembali")
                HStack(spacing: 8) {
                    VStack(alignment: .leading, spacing: 0) {
                        Text("Tes Speed").font(.headline)
                        // a long network name is cut short; the time never is
                        HStack(spacing: 0) {
                            Text(caption).lineLimit(1)
                            if let r = finished { Text(" · \(Self.when(r.date))").fixedSize() }
                        }
                        .font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                    unitSwitch
                }
                .frame(height: 32)
                .padding(.leading, 8)
                .tile("header", glass, padding: 8)
            }
            // the dial's tile splits into the result tiles when the test ends
            if let r = finished {
                SpeedResult(result: r, unit: unit, glass: glass)
            } else {
                dial
            }
            Button {
                if test.running { test.cancel() } else { test.start(network: network) }
            } label: {
                Text(test.running ? "Batal" : test.result == nil ? "Mulai" : "Tes Lagi")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(test.running ? Color.primary : .white)
                    .contentTransition(.opacity)
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .contentShape(Capsule())
                    // glass drops its tint while another app is active, so the blue is a fill of its own
                    .background(Color.blue.gradient.opacity(test.running ? 0 : 0.85), in: Capsule())
                    .glassEffect(.regular.interactive(), in: .capsule)
                    .glassEffectID("action", in: glass)
            }
            .buttonStyle(Press())
            .disabled(!connected && !test.running)
            .opacity(!connected && !test.running ? 0.4 : 1)
        }
        .animation(reduceMotion ? nil : .fluid, value: finished == nil)
        .animation(reduceMotion ? nil : .fluid, value: test.phase)
    }

    private var unitSwitch: some View {
        HStack(spacing: 0) {
            ForEach(SpeedUnit.allCases, id: \.self) { u in
                Button {
                    withAnimation(reduceMotion ? nil : .fluid) { unit = u }
                } label: {
                    Text(u.rawValue)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(unit == u ? .primary : .secondary)
                        .transaction { $0.animation = nil }
                        .frame(width: 46, height: 24)
                        .background {
                            if unit == u {
                                Capsule().fill(Color.primary.opacity(0.16))
                                    .matchedGeometryEffect(id: "unit", in: unitSpace)
                            }
                        }
                        .contentShape(Capsule())
                }
                .buttonStyle(Press())
                .accessibilityAddTraits(unit == u ? .isSelected : [])
            }
        }
        .padding(3)
        .background(Color.primary.opacity(0.07), in: Capsule())
        .fixedSize()
    }

    private var dial: some View {
        VStack(spacing: 0) {
            Spacer(minLength: 10)
            Speedometer(value: unit.value(shown), unit: unit, color: color)
                .animation(reduceMotion ? nil : .smooth(duration: 0.4), value: shown)
                .overlay(alignment: .bottom) {
                    VStack(spacing: -2) {
                        Text(unit.text(shown))
                            .font(.system(size: 34, weight: .bold, design: .rounded)).monospacedDigit()
                        Label(unit.rawValue, systemImage: test.phase == .upload ? "arrow.up" : "arrow.down")
                            .font(.caption.weight(.medium)).foregroundStyle(color)
                    }
                    .offset(y: 4)
                }
            Spacer(minLength: 14)
            HStack(spacing: 0) {
                metric("Download", "arrow.down", test.pendingDown.map(unit.text), unit.rawValue, active: test.phase == .download)
                metric("Upload", "arrow.up", nil, unit.rawValue, active: test.phase == .upload)
                metric("Ping", "timer", nil, "ms", active: false)
            }
            .padding(.bottom, 4)
        }
        .frame(maxHeight: .infinity)
        .tile("main", glass)
    }

    private var caption: String {
        switch test.phase {
        case .download: return "Mengetes download…"
        case .upload: return "Mengetes upload…"
        case .idle: break
        }
        if test.failed { return "Gagal, cek koneksi" }
        return test.result?.network ?? "Memakai kuota internet"
    }

    /// Only the time for a test from today, with the date for older ones.
    private static func when(_ date: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "id_ID")
        f.dateFormat = Calendar.current.isDateInToday(date) ? "HH.mm" : "d MMM HH.mm"
        return f.string(from: date)
    }

    private func metric(_ title: String, _ icon: String, _ value: String?, _ unit: String, active: Bool) -> some View {
        VStack(spacing: 1) {
            Label(title, systemImage: icon).font(.caption)
                .foregroundStyle(active ? AnyShapeStyle(color) : AnyShapeStyle(.secondary))
            HStack(alignment: .firstTextBaseline, spacing: 3) {
                Text(value ?? "–").font(.system(size: 18, weight: .semibold, design: .rounded)).monospacedDigit()
                Text(unit).font(.caption2).foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity)
    }
}

/// Shown once a test is done.
struct SpeedResult: View {
    let result: TestResult
    let unit: SpeedUnit
    let glass: Namespace.ID

    var body: some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                figure("Download", "arrow.down", .blue, result.down, "down")
                figure("Upload", "arrow.up", .green, result.up, "up")
            }
            row("Ping", "timer", .orange) {
                HStack(alignment: .firstTextBaseline, spacing: 3) {
                    Text(String(format: "%.0f", result.ping))
                        .font(.system(size: 17, weight: .semibold, design: .rounded)).monospacedDigit()
                    Text("ms").font(.caption).foregroundStyle(.secondary)
                }
            }
            .tile("main", glass, padding: 10)
            VStack(spacing: 0) {
                use("Video call HD", "video.fill", result.down >= 4e6 && result.up >= 4e6 && result.ping <= 150)
                Divider().padding(.leading, 38)
                use("Streaming 4K", "play.tv.fill", result.down >= 20e6)
                Divider().padding(.leading, 38)
                use("Game online", "gamecontroller.fill", result.down >= 5e6 && result.ping <= 80)
            }
            .frame(maxHeight: .infinity)
            .tile("net", glass, padding: 12)
        }
    }

    private func figure(_ title: String, _ icon: String, _ color: Color, _ bits: Double, _ id: String) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 7) {
                roundIcon(icon, color, 24)
                Text(title).font(.subheadline.weight(.medium)).foregroundStyle(.secondary)
            }
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(unit.text(bits))
                    .font(.system(size: 40, weight: .bold, design: .rounded)).monospacedDigit()
                    .lineLimit(1).minimumScaleFactor(0.6)
                Text(unit.rawValue).font(.caption.weight(.medium)).foregroundStyle(.secondary)
            }
        }
        .tile(id, glass)
    }

    private func row(_ title: String, _ icon: String, _ color: Color, @ViewBuilder _ value: () -> some View) -> some View {
        HStack(spacing: 10) {
            roundIcon(icon, color, 28)
            Text(title)
            Spacer()
            value()
        }
    }

    private func use(_ title: String, _ icon: String, _ ok: Bool) -> some View {
        row(title, icon, .gray) {
            Label(ok ? "Lancar" : "Kurang", systemImage: ok ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                .font(.callout).foregroundStyle(ok ? .green : .orange)
        }
        .frame(maxHeight: .infinity)
    }
}
