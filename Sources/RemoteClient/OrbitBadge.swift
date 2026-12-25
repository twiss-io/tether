import SwiftUI

struct EchoRing {
    let radius: Double
    let opacity: Double

    init(seconds: Double, index: Int, level: Double) {
        let phase = seconds * 0.64 + Double(index) / 3
        let progress = phase - floor(phase)
        let voice = min(1, max(0, level))
        radius = 132 + 130 * progress + 13 * voice
        opacity = (0.65 + 0.35 * voice) * sin(.pi * progress) * (1 - progress)
    }
}

public struct OrbitBadge: View {
    public var working: Bool
    public var listening: Bool
    @State private var started = Date()
    public var level: Double
    @Environment(\.accessibilityReduceMotion) private var reduced
    #if os(iOS)
    @Environment(\.scenePhase) private var scene
    private var active: Bool { scene == .active }
    #else
    // Menu-bar panels stay visible while another Mac app has focus.
    private let active = true
    #endif

    public init(working: Bool = false, listening: Bool = false, level: Double = 0) {
        self.working = working
        self.listening = listening
        self.level = level
    }

    public var body: some View {
        let running = (working || listening) && !reduced && active
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: !running)) { tick in
            OrbitDrawing(seconds: tick.date.timeIntervalSince(started), working: running && working,
                         echo: running && listening && !working,
                         level: running ? level : 0)
                .animation(reduced ? nil : .smooth(duration: 0.13), value: level)
        }
        .onChange(of: running) { if running { started = Date() } }
        .background(.black)
        .aspectRatio(1, contentMode: .fit)
        .accessibilityHidden(true)
    }
}

private struct OrbitDrawing: View, Animatable {
    let seconds: Double
    let working: Bool
    let echo: Bool
    nonisolated var level: Double
    nonisolated var animatableData: Double {
        get { level }
        set { level = newValue }
    }

    var body: some View {
        Canvas { graphics, size in
            let side = min(size.width, size.height)
            let inset = side * (echo ? 0.26 : 0.135)
            if echo {
                for i in 0..<3 {
                    let ring = EchoRing(seconds: seconds, index: i, level: level)
                    let radius = ring.radius * (side - 2 * inset) / 260
                    let rect = CGRect(x: size.width / 2 - radius, y: size.height / 2 - radius,
                                      width: radius * 2, height: radius * 2)
                    graphics.stroke(Path(ellipseIn: rect), with: .color(.white.opacity(ring.opacity)),
                                    lineWidth: max(0.8, side / 180))
                }
            }
            let pose = OrbitPose.sample(seconds: seconds, working: working, level: level)
            graphics.withCGContext { ctx in
                ctx.setFillColor(CGColor(gray: 1, alpha: 1))
                OrbitMark.draw(in: ctx, rect: CGRect(origin: .zero, size: size).insetBy(dx: inset, dy: inset),
                               compact: side <= 44, pose: pose)
            }
        }
    }
}
