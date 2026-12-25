import Foundation
import CoreGraphics
import RemoteCore

/// Maps the phone's normalized coordinates to global screen points (displays left of or above the main one have negative origins).
public enum DisplayMapper {
    static func clamp(_ p: CGPoint, to f: CGRect) -> CGPoint {
        CGPoint(x: min(max(p.x, f.minX), f.maxX - 1), y: min(max(p.y, f.minY), f.maxY - 1))
    }

    public static func globalPoint(normalizedX: Double, normalizedY: Double, display: DisplayInfo) -> CGPoint {
        let nx = normalizedX.isFinite ? normalizedX : 0, ny = normalizedY.isFinite ? normalizedY : 0
        let f = display.frame
        return clamp(CGPoint(x: f.minX + nx * f.width, y: f.minY + ny * f.height), to: f)
    }

    public static func moved(from p: CGPoint, dx: Double, dy: Double, display: DisplayInfo) -> CGPoint {
        let ddx = dx.isFinite ? dx : 0, ddy = dy.isFinite ? dy : 0
        return clamp(CGPoint(x: p.x + ddx, y: p.y + ddy), to: display.frame)
    }
}
