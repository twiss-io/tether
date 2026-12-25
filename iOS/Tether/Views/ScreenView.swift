import SwiftUI
import RemoteCore
import RemoteClient

/// Your Mac's screen, live. View-only until you turn Control on.
struct ScreenView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @Environment(\.displayScale) private var displayScale
    @State private var maxWidth = 1920
    @State private var player = VideoPlayer()
    @State private var mode: TouchMode = .direct
    @State private var zoom = ViewportTransform.identity
    @State private var pinchBase = ViewportTransform.identity
    @State private var showKeyboard = false
    @State private var displayId: UInt32?

    init(initialDisplay: UInt32? = nil) { _displayId = State(initialValue: initialDisplay) }

    @State private var selecting = false
    @State private var area: ScreenArea?
    @State private var question = ""
    @State private var asking = false

    private var viewedDisplay: DisplayInfo? {
        if let displayId { return displays.first { $0.id == displayId } }
        return displays.first(where: { $0.isMain }) ?? displays.first
    }
    private var canSelect: Bool {
        model.backend == .mac && model.session.state == .connected && player.hasPicture &&
        model.session.status?.viewing == true && !model.session.viewingStoppedByMac &&
        model.store.activeRequestId == nil && viewedDisplay != nil
    }

    private var controlling: Bool { model.session.status?.controlling ?? false }
    private var displays: [DisplayInfo] { model.session.status?.displays ?? [] }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            GeometryReader { geo in
                let size = fitted(player.videoSize, in: geo.size)
                ZStack {
                    VideoLayerView(player: player)
                        .frame(width: size.width, height: size.height)
                        .scaleEffect(zoom.scale, anchor: .topLeading)
                        .offset(x: zoom.offset.x, y: zoom.offset.y)
                        .frame(width: size.width, height: size.height, alignment: .topLeading)
                        .clipped()
                        .overlay {
                            if selecting, let display = viewedDisplay {
                                ScreenAreaOverlay(display: display, zoom: zoom) { selection in
                                    Haptics.tap()
                                    area = selection
                                    asking = true
                                }
                            } else if controlling {
                                ControlOverlay(size: size, mode: mode, zoom: zoom, send: send)
                            }
                        }
                        .simultaneousGesture(pinch(size: size), isEnabled: !selecting)
                    if model.session.viewingStoppedByMac {
                        VStack(spacing: 12) {
                            Text("Screen sharing was stopped on the Mac.").font(.system(.callout)).foregroundStyle(Theme.text)
                            Button("Share again") { Task { await model.session.startViewing(displayId: displayId, maxWidth: maxWidth) } }
                                .font(.system(.callout).weight(.semibold))
                        }
                    } else if !player.hasPicture {
                        VStack(spacing: 10) {
                            ProgressView().tint(Theme.accent)
                            Text("Waiting for your Mac's screen…").font(.system(.callout)).foregroundStyle(Theme.secondary)
                        }
                    }
                }
                .frame(width: geo.size.width, height: geo.size.height)
                .onAppear {
                    // Use the current window, including iPad split view and external screens.
                    let pixels = Int((max(geo.size.width, geo.size.height) * displayScale).rounded())
                    if pixels > 0 { maxWidth = pixels }
                    player.start(session: model.session)
                    Task { await model.session.startViewing(displayId: displayId, maxWidth: maxWidth) }
                }
            }
            .accessibilityIdentifier("screenView")
            VStack {
                topBar
                Spacer()
                if !selecting {
                    if showKeyboard && controlling { KeyboardBar(send: send) }
                    bottomBar
                }
            }
        }
        .statusBarHidden()
        .environment(\.colorScheme, .dark)
        .onChange(of: canSelect) {
            if !canSelect { selecting = false; asking = false; area = nil }
        }
        .alert("Ask about this area", isPresented: $asking) {
            TextField("Explain this area", text: $question)
            Button("Ask") {
                guard canSelect, let area, area.displayID == viewedDisplay?.id else { return }
                let request = area.request(question)
                Task { await model.send(request); dismiss() }
            }
            Button("Redraw", role: .cancel) { area = nil }
        } message: {
            Text("Keep the content in place. Your selected AI will see a live crop when it looks. Tether windows are excluded.")
        }
        .onDisappear {
            player.stop()
            Task { await model.session.stopViewing() }
        }
    }

    private var topBar: some View {
        HStack {
            Button { dismiss() } label: {
                Image(systemName: "chevron.down").font(.headline).foregroundStyle(Theme.text).frame(width: 44, height: 44)
                    .glassEffect(.regular.interactive(), in: .circle)
            }
            .accessibilityLabel("Close screen")
            .accessibilityIdentifier("closeScreen")
            Spacer()
            if selecting {
                Button("Cancel") { selecting = false; area = nil }
                    .padding(.horizontal, 14).frame(height: 44).glassEffect(.regular.interactive(), in: .capsule)
            } else if model.backend == .mac {
                Button {
                    showKeyboard = false
                    question = ""
                    selecting = true
                } label: {
                    Image(systemName: "viewfinder").font(.headline).foregroundStyle(Theme.text).frame(width: 44, height: 44)
                        .glassEffect(.regular.interactive(), in: .circle)
                }
                .disabled(!canSelect)
                .accessibilityLabel("Ask about an area")
                .accessibilityIdentifier("askScreenArea")
            }
            if !selecting && displays.count > 1 {
                Menu {
                    ForEach(displays) { d in
                        Button(d.name) { displayId = d.id; zoom = .identity; pinchBase = .identity; Task { await model.session.startViewing(displayId: d.id, maxWidth: maxWidth) } }
                    }
                } label: {
                    Label("Display", systemImage: "display.2").font(.system(.subheadline).weight(.medium)).foregroundStyle(Theme.text)
                        .padding(.horizontal, 14).frame(height: 44).glassEffect(.regular.interactive(), in: .capsule)
                }
            }
        }
        .padding(.horizontal, 16).padding(.top, 8)
    }

    private var bottomBar: some View {
        HStack(spacing: 10) {
            Button {
                Haptics.tap()
                Task { await model.session.send(.control(enabled: !controlling)) }
            } label: {
                Label(controlling ? "Controlling" : "View only", systemImage: controlling ? "cursorarrow.click.2" : "eye")
                    .font(.system(.subheadline).weight(.semibold))
                    .lineLimit(1).fixedSize()
                    .foregroundStyle(controlling ? Theme.onEmber : Theme.text)
                    .padding(.horizontal, 16).frame(height: 44)
                    .glassEffect(controlling ? .regular.tint(Theme.emberSolid).interactive() : .regular.interactive(), in: .capsule)
            }
            .accessibilityIdentifier("controlToggle")
            if controlling {
                Picker("Touch", selection: $mode) {
                    Text("Touch").tag(TouchMode.direct)
                    Text("Trackpad").tag(TouchMode.trackpad)
                }
                .pickerStyle(.segmented).frame(width: 150)
                Button { showKeyboard.toggle() } label: {
                    Image(systemName: "keyboard").font(.headline).foregroundStyle(Theme.text).frame(width: 44, height: 44)
                        .glassEffect(.regular.interactive(), in: .circle)
                }
                .accessibilityLabel("Keyboard")
            }
            Spacer(minLength: 0)
            if zoom != .identity {
                Button("Fit") { withAnimation(.snappy) { zoom = .identity; pinchBase = .identity } }
                    .font(.system(.subheadline).weight(.medium)).foregroundStyle(Theme.text)
                    .padding(.horizontal, 14).frame(height: 44).glassEffect(.regular.interactive(), in: .capsule)
            }
        }
        .padding(.horizontal, 16).padding(.bottom, 10)
    }

    private func send(_ events: [InputEvent]) {
        Task { for e in events { await model.session.send(.input(e)) } }
    }

    private func pinch(size: CGSize) -> some Gesture {
        MagnifyGesture()
            .onChanged { v in
                let scale = min(max(pinchBase.scale * v.magnification, 1), 5)
                let anchor = v.startLocation
                // Keep the point under the fingers in place while zooming.
                let content = CGPoint(x: (anchor.x - pinchBase.offset.x) / pinchBase.scale, y: (anchor.y - pinchBase.offset.y) / pinchBase.scale)
                var offset = CGPoint(x: anchor.x - content.x * scale, y: anchor.y - content.y * scale)
                offset.x = min(0, max(size.width - size.width * scale, offset.x))
                offset.y = min(0, max(size.height - size.height * scale, offset.y))
                zoom = ViewportTransform(scale: scale, offset: offset)
            }
            .onEnded { _ in pinchBase = zoom }
    }

    private func fitted(_ video: CGSize, in box: CGSize) -> CGSize {
        guard video.width > 0, video.height > 0 else { return box }
        let s = min(box.width / video.width, box.height / video.height)
        return CGSize(width: video.width * s, height: video.height * s)
    }
}
