import Foundation
import MacTools

/// Local, short-lived exceptions to Ask Before Acting, bound to the requesting
/// device's pinned public key. No transcripts or device names are stored.
public final class TrustedActions: @unchecked Sendable {
    public static let shared = TrustedActions(defaults: .standard)
    public static let storageKey = "trustedActions.v1"
    private let defaults: UserDefaults
    private let lock = NSLock()
    private var revision = 0
    init(defaults: UserDefaults) { self.defaults = defaults }

    public struct Grant: Codable, Identifiable, Sendable {
        public let id: UUID
        public let owner: Data
        public let action: TrustableAction
        public let expires: Date
    }

    public static func active(in data: Data, now: Date = Date()) -> [Grant] {
        let items = (try? JSONDecoder().decode([Grant].self, from: data)) ?? []
        return items.filter { $0.expires > now && $0.expires.timeIntervalSince(now) <= 30 * 86400 }
    }

    private func read(_ now: Date) -> [Grant] {
        Self.active(in: defaults.data(forKey: Self.storageKey) ?? Data(), now: now)
    }

    private func write(_ grants: [Grant]) {
        defaults.set(try? JSONEncoder().encode(grants), forKey: Self.storageKey)
    }

    func allows(_ action: TrustableAction, owner: Data, now: Date = Date()) -> Bool {
        lock.withLock { read(now).contains { $0.owner == owner && $0.action == action } }
    }

    var currentRevision: Int { lock.withLock { revision } }

    func remember(_ action: TrustableAction, owner: Data, now: Date = Date(), ifRevision: Int? = nil) {
        lock.withLock {
            // A late answer to a pending prompt must not restore a revoked grant.
            guard ifRevision == nil || ifRevision == revision else { return }
            var items = read(now).filter { $0.owner != owner || $0.action != action }
            items.append(Grant(id: UUID(), owner: owner, action: action, expires: now.addingTimeInterval(30 * 86400)))
            write(items)
        }
    }

    public func revoke(owner: Data, action: TrustableAction? = nil) {
        lock.withLock {
            revision &+= 1
            write(read(Date()).filter { $0.owner != owner || (action != nil && $0.action != action) })
        }
    }
}
