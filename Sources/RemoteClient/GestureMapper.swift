import Foundation
import CoreGraphics
import RemoteCore

public enum TouchMode: String, Sendable, CaseIterable { case direct, trackpad }
public enum DragPhase: Sendable { case began, changed, ended }

/// How the live view is zoomed: what's drawn at view point p is the screen content at (p - offset) / scale.
public struct ViewportTransform: Equatable, Sendable {
    public var scale: Double
    public var offset: CGPoint
    public init(scale: Double, offset: CGPoint) { self.scale = scale; self.offset = offset }
    public static let identity = ViewportTransform(scale: 1, offset: .zero)

    /// View point → normalized 0…1 position on the Mac's display.
    public func normalized(_ p: CGPoint, in size: CGSize) -> (Double, Double) {
        let s = scale > 0 ? scale : 1
        let x = (p.x - offset.x) / s / max(size.width, 1)
        let y = (p.y - offset.y) / s / max(size.height, 1)
        return (min(max(x, 0), 1), min(max(y, 0), 1))
    }
}

/// Turns touches on the phone's live view into Mac input events.
/// Direct: you touch where the pointer should go. Trackpad: drag moves the pointer, taps click where it is.
public struct GestureMapper: Sendable {
    public var mode: TouchMode
    public static let trackpadGain = 1.5

    public init(mode: TouchMode) { self.mode = mode }

    private func moveTo(_ p: CGPoint, _ size: CGSize, _ zoom: ViewportTransform) -> InputEvent {
        let (x, y) = zoom.normalized(p, in: size)
        return .moveTo(x: x, y: y)
    }

    public func tap(at p: CGPoint, in size: CGSize, zoom: ViewportTransform) -> [InputEvent] {
        mode == .direct ? [moveTo(p, size, zoom), .click(.left, count: 1)] : [.click(.left, count: 1)]
    }

    public func doubleTap(at p: CGPoint, in size: CGSize, zoom: ViewportTransform) -> [InputEvent] {
        mode == .direct ? [moveTo(p, size, zoom), .click(.left, count: 2)] : [.click(.left, count: 2)]
    }

    public func longPress(at p: CGPoint, in size: CGSize, zoom: ViewportTransform) -> [InputEvent] {
        mode == .direct ? [moveTo(p, size, zoom), .click(.right, count: 1)] : [.click(.right, count: 1)]
    }

    /// Direct: drags with the left button held. Trackpad: moves the pointer by the finger's movement (from = previous point).
    public func drag(from: CGPoint, to: CGPoint, phase: DragPhase, in size: CGSize, zoom: ViewportTransform) -> [InputEvent] {
        switch mode {
        case .trackpad:
            let s = zoom.scale > 0 ? zoom.scale : 1
            return [.moveBy(dx: (to.x - from.x) * Self.trackpadGain / s, dy: (to.y - from.y) * Self.trackpadGain / s)]
        case .direct:
            switch phase {
            case .began: return [moveTo(from, size, zoom), .button(.left, down: true), moveTo(to, size, zoom)]
            case .changed: return [moveTo(to, size, zoom)]
            case .ended: return [moveTo(to, size, zoom), .button(.left, down: false)]
            }
        }
    }

    public func twoFingerPan(dx: Double, dy: Double) -> [InputEvent] { [.scroll(dx: dx, dy: dy)] }
}
