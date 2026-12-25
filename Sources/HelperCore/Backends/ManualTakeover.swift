import Foundation

/// No event contents are stored. Manual input latches until a fresh answer
/// from the request owner, and a second concurrent tool cannot slip through.
final class ManualTakeover: @unchecked Sendable {
    enum Decision { case ready, ask, blocked }
    private enum State { case idle, paused, asking }
    private let lock = NSLock()
    private var current: UUID?
    private var state: State = .idle
    private var task: Task<Void, Never>?

    func begin(_ id: UUID) { lock.withLock { current = id; state = .idle; task = nil } }
    func attach(_ job: Task<Void, Never>, to id: UUID) {
        lock.withLock { if current == id { task = job } else { job.cancel() } }
    }
    func pause() { lock.withLock { if current != nil, state == .idle { state = .paused } } }
    func check(_ id: UUID) -> Decision {
        lock.withLock {
            guard current == id else { return .blocked }
            switch state {
            case .idle: return .ready
            case .paused: state = .asking; return .ask
            case .asking: return .blocked
            }
        }
    }
    func resume(_ id: UUID) { lock.withLock { if current == id { state = .idle } } }
    func end(_ id: UUID) {
        let previous: Task<Void, Never>? = lock.withLock {
            guard current == id else { return nil }
            current = nil
            defer { task = nil }
            return task
        }
        previous?.cancel()
    }
}
