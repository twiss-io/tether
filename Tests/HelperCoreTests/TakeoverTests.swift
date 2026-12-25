import Foundation
import Testing
@testable import HelperCore

@Test func takeoverIsLatchedUntilExplicitResume() {
    let control = ManualTakeover()
    let job = UUID()
    control.pause()
    control.begin(job)
    #expect(control.check(job) == .ready)
    control.pause()
    #expect(control.check(job) == .ask)
    #expect(control.check(job) == .blocked)
    control.resume(job)
    #expect(control.check(job) == .ready)
    control.pause()
    control.end(job)
    #expect(control.check(job) == .blocked)
    #expect(control.check(UUID()) == .blocked)
}
