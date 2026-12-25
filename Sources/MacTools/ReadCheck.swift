import Foundation

/// Retry only an observation, never the action whose effect is being checked.
enum ReadCheck {
    static func until(attempts: Int, gap: Duration, check: () -> Bool) async throws -> Bool {
        for index in 0..<max(1, attempts) {
            if index > 0 { try await Task.sleep(for: gap) }
            try Task.checkCancellation()
            if check() { return true }
        }
        return false
    }
}
