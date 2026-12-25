import Foundation

/// One Claude that's already running and waiting to be told what to do. It serves a single request and ends with it,
/// so requests never share a process. What it was started with has to match exactly, or a new one is started instead.
final class WaitingClaude: @unchecked Sendable {
    struct Recipe: Equatable, Sendable {
        var system: String, claudeInChrome: Bool, askFirst: Bool, resumeToken: String?
    }
    /// It goes away if nobody asks anything for this long.
    static let patience: Double = 600

    private let lock = NSLock()
    private var ready: (recipe: Recipe, slot: UUID, runner: ProcessRunner, until: Date)?
    /// The id a process was started with → the request it was given. Nothing here: nobody to ask, so nothing is allowed.
    private var requests: [UUID: UUID] = [:]

    func request(for slot: UUID) -> UUID? { lock.withLock { requests[slot] } }
    func assign(_ slot: UUID, to request: UUID?) { lock.withLock { requests[slot] = request } }

    /// Makes sure one is waiting with this recipe.
    func keep(_ recipe: Recipe, start: (UUID) throws -> ProcessRunner) {
        let old: ProcessRunner? = lock.withLock {
            if let r = ready, r.recipe == recipe, r.runner.isRunning { ready?.until = Date().addingTimeInterval(Self.patience); return nil }
            let before = ready?.runner, slot = UUID()
            ready = (try? start(slot)).map { (recipe, slot, $0, Date().addingTimeInterval(Self.patience)) }
            if ready != nil { expire(slot, after: Self.patience) }
            return before
        }
        old?.terminate()
    }

    func claim(_ recipe: Recipe) -> (UUID, ProcessRunner)? {
        lock.withLock {
            guard let r = ready, r.recipe == recipe, r.runner.isRunning else { return nil }
            ready = nil
            return (r.slot, r.runner)
        }
    }

    func stop() {
        lock.withLock { () -> ProcessRunner? in let r = ready?.runner; ready = nil; return r }?.terminate()
    }

    private func expire(_ slot: UUID, after seconds: Double) {
        DispatchQueue.global().asyncAfter(deadline: .now() + seconds) { [weak self] in
            guard let self else { return }
            let left: Double? = lock.withLock { ready.flatMap { $0.slot == slot ? $0.until.timeIntervalSinceNow : nil } }
            guard let left else { return }
            if left > 1 { expire(slot, after: left) } else { stop() }
        }
    }
}
