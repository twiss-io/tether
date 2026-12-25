import AppKit
import SwiftUI
import RemoteCore
import RemoteClient

struct ScreenAreaButton: View {
    let model: MacModel
    var body: some View {
        Button("Ask about an area", systemImage: "viewfinder") {
            AreaPicker.shared.start(model: model)
        }
        .labelStyle(.iconOnly).buttonStyle(.borderless)
        .help("Drag around part of your screen to ask about it")
        .disabled(model.backend != .mac || model.store.activeRequestId != nil || model.runtime.privateMode)
    }
}

private final class SelectionPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override func cancelOperation(_ sender: Any?) { AreaPicker.shared.cancel() }
    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { AreaPicker.shared.cancel() } else { super.keyDown(with: event) }
    }
}

@MainActor private final class AreaPicker {
    static let shared = AreaPicker()
    private var panels: [NSPanel] = []
    private weak var chat: NSWindow?

    func start(model: MacModel) {
        guard panels.isEmpty else { return }
        chat = NSApp.keyWindow
        for screen in NSScreen.screens {
            guard let id = (screen.deviceDescription[.init("NSScreenNumber")] as? NSNumber)?.uint32Value else { continue }
            let display = DisplayInfo(id: id, name: screen.localizedName, frame: CGDisplayBounds(id),
                                      scale: screen.backingScaleFactor, isMain: id == CGMainDisplayID())
            let panel = SelectionPanel(contentRect: screen.frame, styleMask: [.borderless], backing: .buffered, defer: false)
            panel.isOpaque = false
            panel.backgroundColor = .clear
            panel.level = .screenSaver
            panel.hasShadow = false
            panel.isReleasedWhenClosed = false
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            panel.contentView = NSHostingView(rootView:
                ScreenAreaOverlay(display: display) { area in
                    Task { @MainActor in self.ask(model: model, area: area) }
                }
                .overlay(alignment: .bottom) {
                    Button("Cancel  ·  Esc") { self.cancel() }
                        .buttonStyle(.borderedProminent).tint(.black).padding(.bottom, 60)
                })
            panels.append(panel)
        }
        guard !panels.isEmpty else { return }
        chat?.orderOut(nil)
        for panel in panels { panel.makeKeyAndOrderFront(nil) }
    }

    func cancel() {
        for panel in panels { panel.orderOut(nil) }
        panels.removeAll()
        chat?.makeKeyAndOrderFront(nil)
        chat = nil
    }

    private func ask(model: MacModel, area: ScreenArea) {
        guard !panels.isEmpty else { return }
        cancel()
        guard !model.runtime.privateMode else { return }
        let alert = NSAlert()
        alert.messageText = "Ask about this area"
        alert.informativeText = "Keep the content in place. Your selected AI will see a live crop when it looks. Tether windows are excluded."
        let question = NSTextField(frame: NSRect(x: 0, y: 0, width: 330, height: 26))
        question.placeholderString = "Explain this area"
        alert.accessoryView = question
        alert.window.initialFirstResponder = question
        alert.addButton(withTitle: "Ask")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let request = area.request(question.stringValue)
        Task { await model.send(request, backend: .mac) }
    }
}
