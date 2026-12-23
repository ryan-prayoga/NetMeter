import AppKit

/// Measuring aid for `--open <s> --frames <file>`: logs late frames and the window's layer classes.
final class FrameLog: NSObject {
    private var link: CADisplayLink?
    private var last = 0.0
    private var frames = 0
    private var lines: [String] = []
    private let started = CACurrentMediaTime()

    func start(on view: NSView) {
        link = view.displayLink(target: self, selector: #selector(step))
        link?.add(to: .main, forMode: .common)
    }

    func mark(_ name: String) { lines.append(String(format: "-- %.2f s: %@", CACurrentMediaTime() - started, name)) }

    @objc private func step(_ link: CADisplayLink) {
        let now = CACurrentMediaTime()
        if last > 0 {
            frames += 1
            let gap = now - last
            if gap > link.duration * 1.5 {
                lines.append(String(format: "%.2f s: %.1f ms (frame %.1f ms)", now - started, gap * 1000, link.duration * 1000))
            }
        }
        last = now
    }

    func finish(_ view: NSView?, to path: String) {
        link?.invalidate()
        var classes: [String: Int] = [:]
        func walk(_ layer: CALayer) {
            let filters = ((layer.filters ?? []) + (layer.backgroundFilters ?? [])).map { "\($0)" }.joined(separator: ",")
            classes["\(type(of: layer))" + (filters.isEmpty ? "" : " [\(filters)]"), default: 0] += 1
            layer.sublayers?.forEach(walk)
        }
        if let layer = view?.layer { walk(layer) }
        let text = "frames \(frames), late \(lines.filter { !$0.hasPrefix("--") }.count)\n" + lines.joined(separator: "\n") + "\nLAYERS\n"
            + classes.sorted { $0.key < $1.key }.map { "\($0.value) \($0.key)" }.joined(separator: "\n") + "\n"
        try? text.write(toFile: path, atomically: true, encoding: .utf8)
    }
}
