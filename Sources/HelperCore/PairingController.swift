import Foundation
import RemoteCore

/// Shows a one-time pairing code (as a QR code) and asks the Mac user to approve each new phone.
@MainActor
public final class PairingController {
    private let store: PairedDeviceStore
    private let approve: (String) async -> Bool
    private var generation = UUID()
    private var window: PairingWindow?
    private var expires: Date?

    public init(store: PairedDeviceStore, approve: @escaping (String) async -> Bool) {
        self.store = store; self.approve = approve
    }

    public var isOpen: Bool { (expires ?? .distantPast) > Date() }

    public func open(macName: String, host: String, port: UInt16, macKey: Data) -> PairingPayload {
        generation = UUID()
        let code = PairingCode.generate()
        let now = Date()
        window = PairingWindow(code: code, opened: now)
        expires = now.addingTimeInterval(120)
        return PairingPayload(macName: macName, host: host, port: port, macKey: macKey, code: code)
    }

    public func close() { window = nil; expires = nil }

    /// True when the code is valid (used once, within 120 s) and the Mac user allows this phone.
    public func handle(deviceName: String, code: String, publicKey: Data, now: Date = Date()) async -> Bool {
        guard var w = window else { return false }
        let ok = w.consume(code, now: now)
        window = w   // keep the count of wrong tries too
        guard ok else { return false }
        let name = String(deviceName.prefix(60))
        // Refresh can open a different window while the approval sheet is visible.
        let requestedWindow = generation
        guard await approve(name), generation == requestedWindow, isOpen else { return false }
        do { try store.add(PairedDevice(name: name, publicKey: publicKey, pairedAt: now)) } catch { return false }
        close()
        return true
    }
}
