import Foundation
import CoreGraphics

/// Keeps at most `maxInFlight` video frames unacknowledged, and notices when the phone has fallen behind.
public struct VideoFlowControl: Sendable {
    public let maxInFlight: Int
    private var lastSent: UInt32 = 0
    private var lastAcked: UInt32 = 0
    private var blockedSince: Date?
    private var smoothSince: Date?

    public init(maxInFlight: Int = 3) { self.maxInFlight = maxInFlight }

    private var inFlight: Int { Int(lastSent &- lastAcked) }

    public mutating func canSend(now: Date = Date()) -> Bool {
        if inFlight < maxInFlight {
            blockedSince = nil
            if smoothSince == nil { smoothSince = now }
            return true
        }
        if blockedSince == nil { blockedSince = now }
        smoothSince = nil
        return false
    }

    public mutating func didSend(seq: UInt32) { lastSent = max(lastSent, seq) }

    /// Acknowledges every frame up to `seq`.
    public mutating func didAck(seq: UInt32) {
        lastAcked = max(lastAcked, min(seq, lastSent))
        if inFlight < maxInFlight { blockedSince = nil }
    }

    /// True after 5 s of sending without being blocked: quality can go back up.
    public func shouldRaiseQuality(now: Date) -> Bool {
        guard let s = smoothSince else { return false }
        return now.timeIntervalSince(s) >= 5
    }

    /// Restart the 5 s clock after raising quality one step.
    public mutating func didRaiseQuality(now: Date) { smoothSince = now }

    /// True once sending has been blocked for over a second.
    public func shouldLowerQuality(now: Date) -> Bool {
        guard let b = blockedSince, inFlight >= maxInFlight else { return false }
        return now.timeIntervalSince(b) > 1
    }
}

public enum StreamGeometry {
    /// Encoded size: at most `maxWidth` wide, aspect kept, both sides even (H.264 needs even sizes).
    public static func size(display: CGSize, maxWidth: Int) -> CGSize {
        let w = (min(Int(display.width), maxWidth) / 2) * 2
        let h = Int((display.height * CGFloat(w) / display.width / 2).rounded()) * 2
        return CGSize(width: w, height: h)
    }
}
