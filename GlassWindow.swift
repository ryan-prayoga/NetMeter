import AppKit
import SwiftUI

final class Presence: ObservableObject { @Published var visible = false }

/// Borderless, see-through window under the menu bar item, like Control Center:
/// the glass tiles float on the desktop, with no popover frame around them.
final class GlassWindow: NSPanel {
    static let margin: CGFloat = 24  // room for the glass shadows
    private let presence = Presence()
    private var outsideClicks: Any?
    private var closedAt = 0.0
    var staysOpen = false            // while measuring
    private(set) var isShown = false

    init() {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false            // the glass casts its own
        level = .popUpMenu
        isReleasedWhenClosed = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
    }

    override var canBecomeKey: Bool { true }
    override func cancelOperation(_ sender: Any?) { dismiss() }  // Esc

    /// The click that closed the panel can also reach the menu bar item; do not reopen on it.
    var justClosed: Bool { ProcessInfo.processInfo.systemUptime - closedAt < 0.3 }

    func present(_ content: some View, under button: NSView) {
        guard let anchor = button.window?.frame, let screen = button.window?.screen ?? NSScreen.main else { return }
        let m = Self.margin
        let width = 320 + 2 * m
        let area = screen.visibleFrame
        let height = min(720, area.height)
        let x = min(max(anchor.midX - width / 2, area.minX - m + 8), area.maxX - width + m - 8)
        contentView = NSHostingView(rootView: Presented(presence: presence, content: content))
        setFrame(NSRect(x: x, y: anchor.minY - height + m - 8, width: width, height: height), display: true)
        isShown = true
        makeKeyAndOrderFront(nil)
        // next turn of the run loop, so SwiftUI has a hidden state to animate from
        DispatchQueue.main.async { self.presence.visible = true }
        outsideClicks = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            guard let self, !self.staysOpen else { return }
            self.dismiss()
        }
    }

    func dismiss() {
        guard isShown else { return }
        isShown = false
        closedAt = ProcessInfo.processInfo.systemUptime
        if let o = outsideClicks { NSEvent.removeMonitor(o); outsideClicks = nil }
        presence.visible = false
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
            guard !self.isShown else { return }  // reopened meanwhile
            self.orderOut(nil)
            self.contentView = nil               // frees the SwiftUI tree
        }
    }
}

private struct Presented<Content: View>: View {
    @ObservedObject var presence: Presence
    let content: Content
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let shown = presence.visible
        content
            .scaleEffect(shown || reduceMotion ? 1 : 0.9, anchor: .top)
            .offset(y: shown || reduceMotion ? 0 : -10)
            .opacity(shown ? 1 : 0)
            .animation(shown ? .spring(response: 0.36, dampingFraction: 0.8) : .easeOut(duration: 0.18), value: shown)
            .padding(GlassWindow.margin)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }
}

/// One spring for everything, so movements that happen together stay together.
extension Animation {
    static let fluid = Animation.spring(response: 0.42, dampingFraction: 0.82)
}

extension View {
    /// A Liquid Glass tile. Tiles sharing an id on two pages morph into each other.
    func tile(_ id: String, _ space: Namespace.ID, radius: CGFloat = 24, padding: CGFloat = 14) -> some View {
        self.padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .glassEffect(.regular, in: .rect(cornerRadius: radius, style: .continuous))
            .glassEffectID(id, in: space)
    }

    /// Round glass button face.
    func glassCircle(_ id: String, _ space: Namespace.ID) -> some View {
        self.font(.system(size: 16, weight: .medium))
            .frame(width: 48, height: 48)
            .contentShape(Circle())
            .glassEffect(.regular.interactive(), in: .circle)
            .glassEffectID(id, in: space)
    }
}
