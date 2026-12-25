import SwiftUI
import RemoteClient

@MainActor @Observable
final class SurfaceLaunch {
    static let shared = SurfaceLaunch()

    struct Route: Identifiable {
        let id = UUID()
        let issued = Date()
        let destination: TetherDestination
        let request: UUID?
        let mac: Data
    }

    var pending: Route?

    func open(_ destination: TetherDestination, request: UUID? = nil) {
        let model = AppModel.shared
        guard let mac = model.mac?.id, model.pendingPair == nil, !model.isPairing, !model.addingMac else { return }
        if let request, !model.store.cards.contains(where: { $0.id == request }) { return }
        pending = Route(destination: destination, request: request, mac: mac)
    }
}
