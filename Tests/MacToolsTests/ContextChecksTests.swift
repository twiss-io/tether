import Foundation
import Testing
@testable import MacTools

struct ContextChecksTests {
    @Test func referencesAreRelativeToTheirOwnWindow() {
        let window = CGRect(x: -800, y: 60, width: 600, height: 450)
        #expect(Screen.position(CGRect(x: -260, y: 90, width: 30, height: 40), in: window) == "top right")
        #expect(Screen.position(CGRect(x: -520, y: 265, width: 40, height: 40), in: window) == "centre")
        #expect(Screen.position(.zero, in: .infinite) == nil)
        #expect(Screen.position(CGRect(x: 0, y: 90, width: 20, height: 20), in: window) == nil)
    }

    @Test func verificationPollsOnlyReadsAndHonoursCancellation() async throws {
        var count = 0
        let ok = try await ReadCheck.until(attempts: 4, gap: .zero) { count += 1; return count == 3 }
        #expect(ok && count == 3)
        count = 0
        let no = try await ReadCheck.until(attempts: 2, gap: .zero) { count += 1; return false }
        #expect(!no && count == 2)
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await ReadCheck.until(attempts: 2, gap: .zero) { Issue.record("cancelled read"); return true }
        }
        await #expect(throws: CancellationError.self) { _ = try await task.value }
    }

    @Test func placementToleratesRoundingButNotWrongSideOrSize() {
        let goal = CGRect(x: 100, y: 100, width: 600, height: 750)
        #expect(Windows.matches(goal.offsetBy(dx: 1, dy: 0), goal))
        #expect(!Windows.matches(goal.offsetBy(dx: 600, dy: 0), goal))
        #expect(!Windows.matches(goal.insetBy(dx: 20, dy: 20), goal))
    }
}
