import Foundation
import RemoteCore

/// Decides which incoming frames can be decoded: frames must follow on from the last one,
/// and after any gap (or at the start) decoding waits for a keyframe. Every frame is acknowledged.
public struct VideoReceiver: Sendable {
    private var highestSeen: UInt32?
    private var lastDelivered: UInt32?
    private var waitingForKey = true

    public init() {}

    public mutating func reset() { self = VideoReceiver() }

    public mutating func accept(_ f: VideoFrame) -> (deliver: Bool, ack: UInt32) {
        if let h = highestSeen, f.seq <= h { return (false, f.seq) }
        highestSeen = f.seq
        if f.isKeyframe { waitingForKey = false; lastDelivered = f.seq; return (true, f.seq) }
        if waitingForKey { return (false, f.seq) }
        if let last = lastDelivered, f.seq != last &+ 1 { waitingForKey = true; return (false, f.seq) }
        lastDelivered = f.seq
        return (true, f.seq)
    }
}
