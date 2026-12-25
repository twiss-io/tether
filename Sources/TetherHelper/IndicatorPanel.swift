import AppKit
import SwiftUI

/// A small always-on-top badge on every display while a phone is viewing or controlling this Mac.
@MainActor
final class IndicatorPanel {
    private var panels: [NSPanel] = []
    private var last: (Bool, Bool, String?) = (false, false, nil)
    var onStop: (() -> Void)?

    init() {
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { guard let self else { return }; self.show(viewing: self.last.0, controlling: self.last.1, phone: self.last.2) }
        }
    }

    func show(viewing: Bool, controlling: Bool, phone: String?) {
        last = (viewing, controlling, phone)
        panels.forEach { $0.orderOut(nil) }
        panels = []
        guard viewing || controlling else { return }
        let text = controlling ? "\(phone ?? "Phone") is controlling" : "\(phone ?? "Phone") is viewing"
        for screen in NSScreen.screens {
            let p = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 260, height: 40), styleMask: [.nonactivatingPanel, .borderless],
                            backing: .buffered, defer: false)
            p.level = .screenSaver
            p.isOpaque = false
            p.backgroundColor = .clear
            p.hasShadow = true
            p.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
            p.sharingType = .none   // keep the badge out of the stream itself
            p.contentViewController = NSHostingController(rootView: Badge(text: text, controlling: controlling, stop: { [weak self] in self?.onStop?() }))
            let f = screen.visibleFrame
            p.setFrameOrigin(NSPoint(x: f.maxX - 276, y: f.maxY - 52))
            p.orderFrontRegardless()
            panels.append(p)
        }
    }
}

private struct Badge: View {
    let text: String
    let controlling: Bool
    let stop: () -> Void
    var body: some View {
        HStack(spacing: 8) {
            Circle().fill(controlling ? Color.orange : Color.blue).frame(width: 8, height: 8)
            Image(systemName: "iphone")
            Text(text).font(.callout.weight(.medium)).lineLimit(1)
            Spacer(minLength: 4)
            Button("Stop", action: stop).buttonStyle(.borderless).foregroundStyle(.red)
        }
        .padding(.horizontal, 12).frame(width: 260, height: 40)
        .background(.regularMaterial, in: Capsule())
    }
}
