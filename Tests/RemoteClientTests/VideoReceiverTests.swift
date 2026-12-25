import Foundation
import Testing
import RemoteCore
@testable import RemoteClient

private func frame(_ seq: UInt32, key: Bool = false) -> VideoFrame { VideoFrame(seq: seq, isKeyframe: key, ptsMicros: UInt64(seq), data: Data([1])) }

/// Feeds frames in order and returns (deliver, ack) for each.
private func feed(_ frames: [VideoFrame]) -> [(Bool, UInt32)] {
    var r = VideoReceiver()
    return frames.map { let v = r.accept($0); return (v.deliver, v.ack) }
}

@Test func receiverDropsOldFrames() {
    let out = feed([frame(1, key: true), frame(2), frame(2), frame(1)])
    #expect(out.map(\.0) == [true, true, false, false])
    #expect(out.map(\.1) == [1, 2, 2, 1])
}

@Test func receiverWaitsForKeyframeAfterGap() {
    let out = feed([frame(1, key: true), frame(3), frame(4), frame(5, key: true), frame(6)])
    #expect(out.map(\.0) == [true, false, false, true, true])
    #expect(out[1].1 == 3)    // still acknowledged
}

@Test func receiverNeedsAKeyframeFirst() {
    let out = feed([frame(7), frame(8, key: true)])
    #expect(out.map(\.0) == [false, true])
}
