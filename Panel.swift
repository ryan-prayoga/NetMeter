import ServiceManagement
import SwiftUI

/// Changes every second. Kept apart from Model so a tick redraws only the speed tiles.
final class Live: ObservableObject {
    @Published var speed = Bytes()
}

final class Model: ObservableObject {
    @Published var history: History = [:]
    @Published var network = ""
    @Published var connected = false
    @Published var needsLocation = false
    @Published var openAtLogin = false
}

enum Period: String, CaseIterable { case today = "Hari Ini", month = "Bulan Ini", all = "Semua" }

private struct Point: Identifiable {
    let id: String      // "yyyy-MM-dd" or "yyyy-MM"
    let label: String
    let title: String
    let bytes: Bytes
    var sum: Double { Double(bytes.rx + bytes.tx) }
}

private var formatters: [String: DateFormatter] = [:]  // main thread only

private func formatter(_ format: String, _ locale: String = "en_US_POSIX") -> DateFormatter {
    if let f = formatters[format + locale] { return f }
    let f = DateFormatter()
    f.locale = Locale(identifier: locale)
    f.dateFormat = format
    formatters[format + locale] = f
    return f
}

struct Panel: View {
    @ObservedObject var model: Model
    let live: Live
    let test: SpeedTest
    var toggleLogin: () -> Void
    var openLocation: () -> Void
    var quit: () -> Void

    @State var period = Period.today
    @State private var selected: Int?
    @State private var hovered: Period?
    /// Hidden each time the panel opens, unless a test is still running.
    @State var showTest = false
    /// The test page takes the same height, so the panel does not resize.
    @State private var usageHeight: CGFloat = 448
    @Namespace private var tabs
    @Namespace private var glass
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var motion: Animation? { reduceMotion ? nil : .fluid }

    private var today: String { formatter("yyyy-MM-dd").string(from: Date()) }
    private var prefix: String { period == .today ? today : period == .month ? String(today.prefix(7)) : "" }

    private func networks(_ prefix: String) -> [(name: String, bytes: Bytes)] {
        var sum: [String: Bytes] = [:]
        for (day, nets) in model.history where day.hasPrefix(prefix) {
            for (name, b) in nets { sum[name] = (sum[name] ?? Bytes()) + b }
        }
        return sum.map { (name: $0.key, bytes: $0.value) }
            .sorted { $0.bytes.rx + $0.bytes.tx > $1.bytes.rx + $1.bytes.tx }
    }

    private func total(_ prefix: String) -> Bytes { networks(prefix).reduce(Bytes()) { $0 + $1.bytes } }

    private func day(_ date: Date, _ label: String) -> Point {
        let key = formatter("yyyy-MM-dd").string(from: date)
        return Point(id: key, label: formatter(label, "id_ID").string(from: date),
                     title: formatter("EEEE, d MMM", "id_ID").string(from: date), bytes: total(key))
    }

    /// Today: the last 7 days. This month: each of its days. All: up to 12 months.
    private var points: [Point] {
        let calendar = Calendar.current
        let now = Date()
        switch period {
        case .today:
            return (0..<7).reversed().map { day(calendar.date(byAdding: .day, value: -$0, to: now)!, "EEE") }
        case .month:
            let start = calendar.dateInterval(of: .month, for: now)!.start
            return calendar.range(of: .day, in: .month, for: now)!.map {
                day(calendar.date(byAdding: .day, value: $0 - 1, to: start)!, "d")
            }
        case .all:
            return Set(model.history.keys.map { String($0.prefix(7)) }).sorted().suffix(12).map { key in
                let date = formatter("yyyy-MM").date(from: key) ?? now
                return Point(id: key, label: formatter("MMM", "id_ID").string(from: date),
                             title: formatter("MMMM yyyy", "id_ID").string(from: date), bytes: total(key))
            }
        }
    }

    var body: some View {
        // blends tiles closer than 4 pt: apart at rest (8 pt), merging only while they move
        GlassEffectContainer(spacing: 4) {
            if showTest {
                SpeedTestPage(test: test, network: model.network, connected: model.connected, glass: glass) {
                    withAnimation(motion) { showTest = false }
                }
                .frame(height: usageHeight)
            } else {
                usagePage
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { usageHeight = $0 }
            }
        }
        .frame(width: 320)
        .onReceive(NotificationCenter.default.publisher(for: .benchStep)) { note in
            withAnimation(motion) {
                if let p = note.object as? Period { period = p } else { showTest.toggle() }
            }
        }
    }

    private var usagePage: some View {
        VStack(spacing: 8) {
            header
            tabBar
            usage
            SpeedTiles(live: live, glass: glass)
            networkSection
        }
        // changed text would otherwise be blended again on every frame; only the big number fades
        .contentTransition(.identity)
    }

    /// Segmented control whose selection pill slides between tabs.
    private var tabBar: some View {
        HStack(spacing: 2) {
            ForEach(Period.allCases, id: \.self) { p in
                Button {
                    withAnimation(motion) { period = p; selected = nil }
                } label: {
                    Text(p.rawValue)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(period == p ? .primary : .secondary)
                        .transaction { $0.animation = nil }
                        .frame(maxWidth: .infinity, minHeight: 30)
                        .background {
                            if period == p {
                                Capsule()
                                    .fill(Color.primary.opacity(0.14))
                                    .matchedGeometryEffect(id: "pill", in: tabs)
                            } else if hovered == p {
                                Capsule().fill(Color.primary.opacity(0.05))
                            }
                        }
                        .contentShape(Capsule())
                }
                .buttonStyle(Press())
                .onHover { inside in
                    withAnimation(.easeOut(duration: 0.15)) { hovered = inside ? p : nil }
                }
                .accessibilityAddTraits(period == p ? .isSelected : [])
            }
        }
        .tile("tabs", glass, radius: 19, padding: 4)
    }

    private var header: some View {
        HStack(spacing: 8) {
            HStack(spacing: 10) {
                roundIcon(model.connected ? "wifi" : "wifi.slash", model.connected ? .blue : .gray, 32)
                VStack(alignment: .leading, spacing: 0) {
                    Text(model.network).font(.headline).lineLimit(1)
                    Text(model.connected ? "Tersambung" : "Tidak tersambung")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            .tile("header", glass, padding: 8)
            Button {
                withAnimation(motion) { showTest = true }
            } label: {
                Image(systemName: "gauge.with.needle").glassCircle("left", glass)
            }
            .buttonStyle(Press())
            .help("Tes Speed")
            .accessibilityLabel("Tes Speed")
            Menu {
                Toggle("Buka Saat Login", isOn: Binding(get: { model.openAtLogin }, set: { _ in toggleLogin() }))
                if model.needsLocation { Button("Izinkan Lokasi…", action: openLocation) }
                Divider()
                Button("Keluar dari NetMeter", action: quit)
            } label: {
                Image(systemName: model.needsLocation ? "exclamationmark" : "ellipsis").glassCircle("menu", glass)
            }
            .menuStyle(.button).buttonStyle(Press()).menuIndicator(.hidden).fixedSize()
            .accessibilityLabel("Menu")
        }
    }

    private var usage: some View {
        let data = points
        let pick = data.indices.contains(selected ?? -1) ? data[selected!] : nil
        let sum = pick?.bytes ?? total(prefix)
        let used = data.filter { $0.sum > 0 }
        let average = used.map(\.sum).reduce(0, +) / Double(max(used.count, 1))
        let caption = pick?.title ?? (period == .today ? "Pemakaian hari ini" : period == .month ? "Pemakaian bulan ini" : "Total pemakaian")
        return VStack(alignment: .leading, spacing: 8) {
            VStack(alignment: .leading, spacing: 0) {
                Text(caption).font(.subheadline).foregroundStyle(.secondary)
                Text(size(sum.rx + sum.tx))
                    .font(.system(size: 30, weight: .bold, design: .rounded)).monospacedDigit()
                    .contentTransition(.opacity)  // rolling digits dropped frames
                Text("↓ \(size(sum.rx))   ↑ \(size(sum.tx))")
                    .font(.caption).foregroundStyle(.secondary).monospacedDigit()
            }
            UsageChart(points: data, average: used.count > 1 ? average : nil,  // an average of one bar says nothing
                       labelEvery: period == .month ? 7 : 1, selected: $selected)
                .frame(height: 118)
        }
        .tile("main", glass)
    }

    private var networkSection: some View {
        let list = networks(prefix)
        let slots = CGFloat(min(max(networks("").count, 1), 3))
        let rows = VStack(spacing: 0) {
            ForEach(Array(list.enumerated()), id: \.element.name) { index, item in
                if index > 0 { Divider().padding(.leading, 36) }
                HStack(spacing: 10) {
                    roundIcon(item.name == "Ethernet/USB" ? "cable.connector" : "wifi",
                          item.name == model.network && model.connected ? .blue : .gray, 26)
                    VStack(alignment: .leading, spacing: 0) {
                        Text(item.name).lineLimit(1)
                        Text("↓ \(size(item.bytes.rx))  ↑ \(size(item.bytes.tx))")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Text(size(item.bytes.rx + item.bytes.tx)).foregroundStyle(.secondary)
                }
                .monospacedDigit()
                .padding(.vertical, 6)
            }
            if list.isEmpty {
                Text("Belum ada data").font(.caption).foregroundStyle(.secondary).padding(.vertical, 6)
            }
        }
        return VStack(alignment: .leading, spacing: 2) {
            Text("Jaringan").font(.subheadline).foregroundStyle(.secondary)
            Group {
                ScrollView { rows }.scrollBounceBehavior(.basedOnSize)
            }
            .frame(height: slots * 45, alignment: .top)
        }
        .tile("net", glass)
    }
}

private struct SpeedTiles: View {
    @ObservedObject var live: Live
    let glass: Namespace.ID

    var body: some View {
        HStack(spacing: 8) {
            speed("Download", "arrow.down", .blue, live.speed.rx, "down")
            speed("Upload", "arrow.up", .green, live.speed.tx, "up")
        }
    }

    private func speed(_ title: String, _ icon: String, _ color: Color, _ value: UInt64, _ id: String) -> some View {
        HStack(spacing: 8) {
            roundIcon(icon, color, 28)
            VStack(alignment: .leading, spacing: 0) {
                Text(title).font(.caption).foregroundStyle(.secondary)
                // no rolling-digit animation: once a second it took 26% CPU and kept growing memory
                Text("\(size(value))/s")
                    .font(.system(.body, design: .rounded).weight(.semibold)).monospacedDigit()
            }
        }
        .tile(id, glass, padding: 10)
    }
}

/// Round icon as used in Control Center.
func roundIcon(_ icon: String, _ color: Color, _ diameter: CGFloat) -> some View {
    Image(systemName: icon)
        .font(.system(size: diameter * 0.45, weight: .semibold))
        .foregroundStyle(.white)
        .frame(width: diameter, height: diameter)
        .background(color.gradient, in: Circle())
}

extension Notification.Name { static let benchStep = Notification.Name("benchStep") }

/// Plain shapes instead of Swift Charts, whose redraw blocked the animation for several frames.
private struct UsageChart: View {
    let points: [Point]
    let average: Double?
    let labelEvery: Int
    @Binding var selected: Int?

    /// Smallest round number at or above the tallest bar.
    static func top(_ value: Double) -> Double {
        let v = max(value, 1000)
        let unit = pow(10, floor(log10(v)))
        return unit * ([1, 2, 4, 5].first { v <= $0 * unit } ?? 10)
    }

    var body: some View {
        let top = Self.top(points.map(\.sum).max() ?? 0)
        GeometryReader { geo in
            let plot = CGSize(width: geo.size.width - 50, height: geo.size.height - 18)
            let slot = plot.width / CGFloat(max(points.count, 1))
            ZStack(alignment: .topLeading) {
                ForEach(0..<3) { i in
                    let y = plot.height * CGFloat(i) / 2
                    Rectangle().fill(Color.primary.opacity(0.12)).frame(width: plot.width, height: 1).offset(y: y)
                    Text(size(UInt64(top * Double(2 - i) / 2)))
                        .font(.caption2).foregroundStyle(.secondary).fixedSize()
                        .offset(x: plot.width + 6, y: y - 7)
                }
                ForEach(Array(points.enumerated()), id: \.offset) { i, p in
                    let height = p.sum > 0 ? max(plot.height * p.sum / top, 2) : 0
                    RoundedRectangle(cornerRadius: min(4, slot * 0.2), style: .continuous)
                        .fill(Color.blue)  // a gradient is redrawn on every frame of the resize
                        .frame(width: min(24, slot * 0.62), height: height)
                        .opacity(selected == nil || selected == i ? 1 : 0.35)
                        .position(x: slot * (CGFloat(i) + 0.5), y: plot.height - height / 2)
                    if i % labelEvery == 0 {
                        Text(p.label).font(.caption2).foregroundStyle(.secondary).fixedSize()
                            .position(x: slot * (CGFloat(i) + 0.5), y: plot.height + 11)
                    }
                }
                if let average {
                    Path { $0.move(to: .zero); $0.addLine(to: CGPoint(x: plot.width, y: 0)) }
                        .stroke(Color.green, style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
                        .frame(height: 1)
                        .offset(y: plot.height * (1 - average / top))
                }
            }
            .contentShape(Rectangle())
            .onContinuousHover { phase in
                var hit: Int?
                if case .active(let at) = phase, at.x >= 0, at.x < plot.width { hit = min(Int(at.x / slot), points.count - 1) }
                if hit != selected { withAnimation(.smooth(duration: 0.2)) { selected = hit } }
            }
        }
        .accessibilityElement()
        .accessibilityLabel("Grafik pemakaian")
        .accessibilityValue(points.filter { $0.sum > 0 }.map { "\($0.title) \(size($0.bytes.rx + $0.bytes.tx))" }.joined(separator: ", "))
    }
}

struct Press: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.94 : 1)
            .animation(.spring(response: 0.25, dampingFraction: 0.6), value: configuration.isPressed)
    }
}
