import Foundation
import RemoteCore

/// What's been asked, how it went, and what it cost. Stays on this Mac (and the phone that asked).
public final class UsageLog: @unchecked Sendable {
    struct Row: Codable {
        var owner: Data?
        var entry: UsageEntry
        init(owner: Data?, entry: UsageEntry) { self.owner = owner; self.entry = entry }
    }
    public static let keepCount = 500, keepDays = 90.0
    private let file: JSONFile<Row>
    private let lock = NSLock()
    private let now: @Sendable () -> Date

    public init(url: URL, now: @escaping @Sendable () -> Date = { Date() }) { file = JSONFile(url: url); self.now = now }

    func add(_ e: UsageEntry, owner: Data?) {
        lock.withLock {
            let oldest = now().addingTimeInterval(-Self.keepDays * 86_400)
            var e = e
            e.text = String(e.text.prefix(300))
            try? file.save(Array((file.load().filter { $0.entry.at > oldest } + [Row(owner: owner, entry: e)]).suffix(Self.keepCount)))
        }
    }

    func forget(owner: Data) { lock.withLock { try? file.save(file.load().filter { $0.owner != owner }) } }
    public func clear() { lock.withLock { try? file.save([]) } }

    /// The last 7 days for one phone (nil: everyone), newest first.
    public func report(owner: Data? = nil) -> UsageReport {
        let since = now().addingTimeInterval(-7 * 86_400)
        let week = lock.withLock { file.load() }.filter { (owner == nil || $0.owner == owner) && $0.entry.at > since }.map(\.entry)
        return UsageReport(requests: week.count, worked: week.filter { $0.status == .done }.count, failed: week.filter { $0.status == .failed }.count,
                           instant: week.filter { $0.how == UsageEntry.instant }.count, costUSD: week.compactMap(\.costUSD).reduce(0, +), latest: Array(week.reversed().prefix(50)))
    }
}
