import CoreGraphics
import Foundation

/// Shared by the live mark, the menu bar, and the icon exporter.
struct OrbitPose: Equatable {
    static let period = 2.8
    static let rest = OrbitPose(scale: 1, tilt: 0, phase: nil)
    let scale: Double
    let tilt: Double
    let phase: Double?

    static func sample(seconds: Double, working: Bool, level: Double, reduced: Bool = false) -> Self {
        guard !reduced else { return .rest }
        if working {
            let angle = seconds.truncatingRemainder(dividingBy: period) / period * 2 * .pi
            return Self(scale: 1 + 0.035 * sin(angle), tilt: 0.14 * sin(angle), phase: angle - .pi / 2)
        }
        let amplitude = min(1, max(0, level))
        return Self(scale: 1 + 0.07 * amplitude, tilt: -0.10 * amplitude, phase: nil)
    }
}

public enum OrbitMark {
    static func starPath(scale: Double) -> CGPath {
        let star = CGMutablePath()
        let x = 104 * scale, y = 130 * scale
        star.move(to: CGPoint(x: 0, y: -y))
        for sign: CGFloat in [1, -1] {
            star.addCurve(to: CGPoint(x: sign*x, y: 0), control1: CGPoint(x: sign*0.10*x, y: -sign*0.31*y),
                          control2: CGPoint(x: sign*0.33*x, y: -sign*0.09*y))
            star.addCurve(to: CGPoint(x: 0, y: sign*y), control1: CGPoint(x: sign*0.33*x, y: sign*0.09*y),
                          control2: CGPoint(x: sign*0.10*x, y: sign*0.31*y))
        }
        star.closeSubpath()
        return star
    }

    public static func draw(in context: CGContext, rect: CGRect, compact: Bool) {
        draw(in: context, rect: rect, compact: compact, pose: .rest)
    }

    static func draw(in ctx: CGContext, rect: CGRect, compact: Bool, pose: OrbitPose) {
        ctx.saveGState()
        defer { ctx.restoreGState() }
        let unit = min(rect.width, rect.height) / 260
        ctx.translateBy(x: rect.midX, y: rect.midY)
        ctx.scaleBy(x: unit, y: unit)
        ctx.beginTransparencyLayer(auxiliaryInfo: nil)
        defer { ctx.endTransparencyLayer() }

        let angle = -0.388 + pose.tilt
        let outer: CGFloat = compact ? 37 : 32
        let inner: CGFloat = compact ? 17 : 20
        let gap: CGFloat = compact ? 16 : 10
        let offset: CGFloat = compact ? -2 : -3
        let star = starPath(scale: pose.scale)

        func ring(front: Bool) {
            ctx.saveGState()
            defer { ctx.restoreGState() }
            ctx.rotate(by: angle)
            ctx.clip(to: CGRect(x: -150, y: front ? -2 : -150, width: 300, height: 152))
            ctx.addEllipse(in: CGRect(x: -125, y: -outer, width: 250, height: 2*outer))
            ctx.addEllipse(in: CGRect(x: -103, y: offset-inner, width: 206, height: 2*inner))
            ctx.fillPath(using: .evenOdd)
        }

        // Draw the travelling point behind the star on the far side only.
        func satellite(front: Bool) {
            guard let phase = pose.phase, (sin(phase) >= 0) == front else { return }
            ctx.saveGState()
            defer { ctx.restoreGState() }
            ctx.rotate(by: angle)
            ctx.translateBy(x: 114*cos(phase), y: (outer+inner)*0.5*sin(phase) + offset*0.5)
            let r = 13 + 3*sin(phase)
            ctx.clearEllipse(radius: r + 5)
            ctx.fillEllipse(in: CGRect(x: -r, y: -r, width: 2*r, height: 2*r))
        }
        ring(front: false)
        satellite(front: false)
        ctx.saveGState()
        ctx.setBlendMode(.clear)
        ctx.addPath(star)
        ctx.setLineJoin(.round)
        ctx.setLineWidth(compact ? 19 : 12)
        ctx.strokePath()
        ctx.restoreGState()
        ctx.addPath(star)
        ctx.fillPath()
        ctx.saveGState()
        ctx.rotate(by: angle)
        ctx.clip(to: CGRect(x: -103, y: 0, width: 206, height: 70))
        ctx.setBlendMode(.clear)
        ctx.setLineWidth(gap * 2)
        ctx.strokeEllipse(in: CGRect(x: -103, y: offset-inner, width: 206, height: 2*inner))
        ctx.restoreGState()
        ring(front: true)
        satellite(front: true)
    }
}

private extension CGContext {
    func clearEllipse(radius r: CGFloat) {
        saveGState()
        setBlendMode(.clear)
        fillEllipse(in: CGRect(x: -r, y: -r, width: 2*r, height: 2*r))
        restoreGState()
    }
}
