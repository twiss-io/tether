import Foundation

/// When something was last heard from.
final class ActivityClock: @unchecked Sendable {
    private let lock = NSLock()
    private var last = Date()
    func touch() { lock.withLock { last = Date() } }
    var idle: TimeInterval { lock.withLock { Date().timeIntervalSince(last) } }
}
