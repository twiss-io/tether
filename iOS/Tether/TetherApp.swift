import SwiftUI
import RemoteCore
import RemoteClient

@main
struct TetherApp: App {
    @UIApplicationDelegateAdaptor(PushDelegate.self) private var pushDelegate
    @State private var model = AppModel.shared
    @Environment(\.scenePhase) private var phase

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(model)
                .tint(Theme.accent)
                .onOpenURL { url in
                    if url.host == "job" {
                        if let id = JobActivity.requestID(url) { SurfaceLaunch.shared.open(.jobs, request: id) }
                    } else { model.propose(url: url) }
                }
                .onChange(of: model.mac?.id) {
                    model.desk.reset()
                    SurfaceLaunch.shared.pending = nil
                    model.jobs.macChanged()
                    model.jobs.publishStatus(force: true)
                }
                .onChange(of: model.session.state, initial: true) { model.jobs.publishStatus(); JobPush.shared.refresh() }
                .onChange(of: model.store.cards, initial: true) { model.jobs.refreshActivity(); model.jobs.publishStatus() }
                .onChange(of: phase) {
                    switch phase {
                    case .inactive: model.jobs.leaving()
                    case .active: model.jobs.returned(); model.session.checkConnection(); JobPush.shared.refresh()
                    default: break
                    }
                }
        }
    }
}

struct RootView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        ZStack {
            Backdrop()
            if model.identityUnavailable {
                ContentUnavailableView("Unlock your iPhone", systemImage: "lock.shield",
                    description: Text("Tether couldn’t access its pairing key. Unlock your iPhone, then quit and reopen Tether. If this keeps happening, check the app’s signing settings."))
            } else if model.mac == nil || model.addingMac { PairingView() } else { ChatView().id(model.mac?.id) }
            OrbitSplash()
        }
        .sheet(item: Binding(get: { model.pendingPair.map(PendingPairing.init) }, set: { if $0 == nil { model.pendingPair = nil } })) { p in
            ConfirmPairingView(payload: p.payload, replacing: model.mac)
        }
    }
}

struct PendingPairing: Identifiable {
    let payload: PairingPayload
    var id: String { payload.code }
}

/// Shown before pairing from any scanned or opened link, so a link can't silently switch your Mac.
struct ConfirmPairingView: View {
    @Environment(AppModel.self) private var model
    let payload: PairingPayload
    let replacing: PairedMac?

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("Pair with \(payload.macName)?").font(.system(size: 26, weight: .bold)).foregroundStyle(Theme.text)
            VStack(alignment: .leading, spacing: 6) {
                Text("Check this code matches the one in the Mac's pairing window:").font(.system(.callout)).foregroundStyle(Theme.secondary)
                Text(PairingCheck.fingerprint(payload.macKey)).font(.system(.title3, design: .monospaced).weight(.semibold)).foregroundStyle(Theme.accent)
                    .accessibilityIdentifier("pairFingerprint")
                Text("\(payload.host):\(String(payload.port))").font(Theme.code).foregroundStyle(Theme.secondary)
            }
            if let old = replacing, old.id != payload.macKey {
                Text("This switches from \(old.name). You can switch back in Settings.")
                    .font(.system(.callout)).foregroundStyle(Theme.accent)
            }
            Spacer()
            Button { Task { await model.pair(payload) } } label: { Text("Pair").font(.headline).frame(maxWidth: .infinity) }
                .buttonStyle(.glassProminent).controlSize(.extraLarge).accessibilityIdentifier("confirmPair")
            Button("Cancel") { model.pendingPair = nil }.frame(maxWidth: .infinity).foregroundStyle(Theme.secondary)
        }
        .padding(24)
        .presentationDetents([.medium])
    }
}
