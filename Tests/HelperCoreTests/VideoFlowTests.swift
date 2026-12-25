import Foundation
import CoreGraphics
import Testing
@testable import HelperCore

@Test func flowAllowsThreeInFlight() {
    var f = VideoFlowControl()
    var allowed: [Bool] = []
    for s in 1...3 { allowed.append(f.canSend()); f.didSend(seq: UInt32(s)) }
    allowed.append(f.canSend())
    #expect(allowed == [true, true, true, false])
}

@Test func ackFreesSlot() {
    var f = VideoFlowControl()
    for s in 1...3 { f.didSend(seq: UInt32(s)) }
    f.didAck(seq: 2)            // acks everything up to 2
    let a = f.canSend()
    f.didSend(seq: 4)
    let b = f.canSend()
    f.didSend(seq: 5)
    let c = f.canSend()
    #expect([a, b, c] == [true, true, false])
}

@Test func blockedOverOneSecondLowersQuality() {
    var f = VideoFlowControl()
    let t0 = Date()
    for s in 1...3 { f.didSend(seq: UInt32(s)) }
    #expect(!f.shouldLowerQuality(now: t0.addingTimeInterval(0.5)))
    _ = f.canSend(now: t0)
    #expect(f.shouldLowerQuality(now: t0.addingTimeInterval(1.5)))
    f.didAck(seq: 3)
    #expect(!f.shouldLowerQuality(now: t0.addingTimeInterval(1.6)))
}

@Test func encoderSettingsScaleDown() {
    #expect(StreamGeometry.size(display: CGSize(width: 3024, height: 1964), maxWidth: 1600) == CGSize(width: 1600, height: 1040))
    #expect(StreamGeometry.size(display: CGSize(width: 1280, height: 800), maxWidth: 1600) == CGSize(width: 1280, height: 800))
    #expect(StreamGeometry.size(display: CGSize(width: 1921, height: 1081), maxWidth: 4000) == CGSize(width: 1920, height: 1080))
}

@Test func qualityRecoversAfterSmoothSending() {
    var f = VideoFlowControl()
    let t0 = Date()
    for s in 1...3 { f.didSend(seq: UInt32(s)) }
    _ = f.canSend(now: t0)
    #expect(f.shouldLowerQuality(now: t0.addingTimeInterval(1.5)))
    f.didAck(seq: 3)
    #expect(!f.shouldRaiseQuality(now: t0.addingTimeInterval(2)))       // too soon after trouble
    _ = f.canSend(now: t0.addingTimeInterval(2))
    #expect(f.shouldRaiseQuality(now: t0.addingTimeInterval(7.6)))     // 5 s of smooth sending
}

/// Ten seconds of 30 fps capture to a phone that acknowledges slowly, then catches up.
@Test func slowPhoneSimulation() {
    var f = VideoFlowControl()
    var seq: UInt32 = 0, acked: UInt32 = 0, sent = 0, maxInFlight = 0, lowered = false, raised = false
    let start = Date()
    for tick in 0..<600 {                                   // 20 s at 30 fps
        let now = start.addingTimeInterval(Double(tick) / 30)
        let slow = tick < 300                               // first 10 s: phone acks every 200 ms
        if slow ? tick % 6 == 0 : true { f.didAck(seq: seq); acked = seq }
        if f.canSend(now: now) { seq += 1; f.didSend(seq: seq); sent += 1 }
        maxInFlight = max(maxInFlight, Int(seq - acked))
        if f.shouldLowerQuality(now: now) { lowered = true }
        if !slow, f.shouldRaiseQuality(now: now) { raised = true; f.didRaiseQuality(now: now) }
    }
    #expect(maxInFlight <= 3)
    #expect(sent < 600)              // frames were skipped while the phone was slow…
    #expect(sent > 400)              // …but it kept going
    #expect(raised)                  // and quality came back once it caught up
    _ = lowered
}
