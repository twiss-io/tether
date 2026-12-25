import SwiftUI

struct OrbitLaunch {
    static let duration = 1.65
    let trace, fill, sweep, pulse: Double
    let title: Double
    let opacity: Double

    init(seconds: Double) {
        func ease(_ start: Double, _ end: Double) -> Double {
            let x = min(1, max(0, (seconds - start) / (end - start)))
            return x * x * (3 - 2 * x)
        }
        trace = ease(0, 0.68)
        fill = ease(0.46, 0.74)
        sweep = ease(0.38, 0.96)
        pulse = ease(0.89, 1.38)
        title = ease(0.68, 1)
        opacity = 1 - ease(1.26, Self.duration)
    }
    func draw(in graphics: GraphicsContext, size: CGSize) {
        var g = graphics
        g.translateBy(x: size.width / 2, y: size.height / 2)
        let unit = min(size.width, size.height) / 520
        g.scaleBy(x: unit, y: unit)

        func spark(_ point: CGPoint, radius: CGFloat) {
            guard radius > 0 else { return }
            var glow = g
            glow.addFilter(.shadow(color: .white, radius: 5))
            glow.fill(Path(ellipseIn: CGRect(x: point.x - radius, y: point.y - radius,
                                             width: radius * 2, height: radius * 2)), with: .color(.white))
        }

        if sweep == 1 {
            // Resolve to the exact app mark once the pen lifts.
            g.withCGContext { ctx in
                ctx.setFillColor(CGColor(gray: 1, alpha: 1))
                OrbitMark.draw(in: ctx, rect: CGRect(x: -130, y: -130, width: 260, height: 260), compact: false)
            }
        } else {
            func ring(front: Bool) {
                let start = front ? 0.5 : 0.0
                guard sweep > start else { return }
                var path = Path()
                path.addArc(center: .zero, radius: 1, startAngle: .radians(.pi + start * 2 * .pi),
                            endAngle: .radians(.pi + min(sweep, start + 0.5) * 2 * .pi), clockwise: false)
                let arc = path.applying(CGAffineTransform(rotationAngle: -0.388)
                    .translatedBy(x: 0, y: -1.5).scaledBy(x: 114, y: 26))
                if front {
                    g.stroke(arc, with: .color(.black), style: StrokeStyle(lineWidth: 28, lineCap: .round))
                }
                g.stroke(arc, with: .color(.white), style: StrokeStyle(lineWidth: front ? 15 : 10, lineCap: .round))
                if sweep <= start + 0.5, let tip = arc.currentPoint {
                    spark(tip, radius: 11 + 4 * sin(.pi * sweep))
                }
            }
            ring(front: false)
            let star = Path(OrbitMark.starPath(scale: 1))
            g.fill(star, with: .color(.black))
            g.stroke(star, with: .color(.black), style: StrokeStyle(lineWidth: 13, lineJoin: .round))
            if fill < 1 {
                let pen = star.trimmedPath(from: 0, to: trace)
                g.stroke(pen, with: .color(.white), style: StrokeStyle(lineWidth: 5 * (1 - fill), lineCap: .round, lineJoin: .round))
                if let tip = pen.currentPoint { spark(tip, radius: 8 * (1 - fill)) }
            }
            g.fill(star, with: .color(.white.opacity(fill)))
            ring(front: true)
        }
        if pulse > 0 && pulse < 1 {
            let r = 132 + 122 * pulse
            g.stroke(Path(ellipseIn: CGRect(x: -r, y: -r, width: 2*r, height: 2*r)),
                     with: .color(.white.opacity(0.42 * (1 - pulse))), lineWidth: 3)
        }
    }

}

/// Short in-app reveal. The underlying content loads concurrently.
public struct OrbitSplash: View {
    @Environment(\.accessibilityReduceMotion) private var reduced
    @State private var started: Date?
    @State private var finished = false

    public init() {}

    public var body: some View {
        if !finished {
            ZStack {
                if started == nil { Color.black }
                if let started {
                    TimelineView(.animation(minimumInterval: 1.0 / 60)) { tick in
                        let frame = OrbitLaunch(seconds: tick.date.timeIntervalSince(started))
                        VStack(spacing: 20) {
                            Canvas { graphics, size in
                                frame.draw(in: graphics, size: size)
                            }
                            .frame(width: 256, height: 256)
                            .padding(-64)
                            Text("Tether").font(.system(size: 34, weight: .semibold)).tracking(-1)
                                .foregroundStyle(.white).opacity(frame.title).offset(y: 12 * (1 - frame.title))
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(.black)
                        .opacity(frame.opacity)
                    }
                }
            }
            .ignoresSafeArea()
            .contentShape(Rectangle())
            .onTapGesture { finished = true }
            .accessibilityHidden(true)
            .task(id: reduced) {
                guard !reduced else { finished = true; return }
                started = Date()
                do { try await Task.sleep(for: .seconds(OrbitLaunch.duration)) } catch { return }
                finished = true
            }
        }
    }
}
