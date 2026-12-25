import SwiftUI

/// Monochrome surfaces keep the Orbit mark legible in both appearances.
/// Semantic colours are reserved for availability and destructive actions.
enum Theme {
    private static func dynamic(_ light: UInt32, _ dark: UInt32) -> Color {
        Color(uiColor: UIColor { UIColor(hex: $0.userInterfaceStyle == .dark ? dark : light) })
    }

    static let base = dynamic(0xF5F6F9, 0x0B0D11)
    static let glow = dynamic(0x8CA6D5, 0x708AC4)
    static let text = dynamic(0x151516, 0xFAFAFA)
    static let secondary = dynamic(0x616165, 0xAEAEB4)
    static let surface = dynamic(0xFFFFFF, 0x191C23)
    static let raised = dynamic(0xECECEF, 0x2C2C2F)
    static let accent = text
    static let good = dynamic(0x087354, 0x5FD3A6)
    static let danger = dynamic(0xBE2923, 0xFF7770)

    static let emberSolid = text
    static let ember = LinearGradient(colors: [dynamic(0x363639, 0xFFFFFF), text],
                                      startPoint: .topLeading, endPoint: .bottomTrailing)
    static let onEmber = dynamic(0xFFFFFF, 0x131314)
    static let code = Font.system(.footnote, design: .monospaced)
}

extension UIColor {
    convenience init(hex: UInt32) {
        self.init(red: CGFloat(hex >> 16 & 0xFF) / 255, green: CGFloat(hex >> 8 & 0xFF) / 255, blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
    }
}

struct Backdrop: View {
    var glow: Double = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Theme.base
            .overlay {
                RadialGradient(colors: [Theme.text.opacity(0.105), .clear], center: .bottom,
                               startRadius: 0, endRadius: 410)
                    .opacity(reduceMotion ? (glow > 0 ? 0.6 : 0) : glow)
            }
            .animation(reduceMotion ? nil : .smooth(duration: 0.22), value: glow)
            .ignoresSafeArea()
            .accessibilityHidden(true)
    }
}

/// A short entrance for groups, independent of microphone activity.
struct Arrival: ViewModifier {
    let delay: Double
    @Environment(\.accessibilityReduceMotion) private var reduced
    @State private var visible = false
    func body(content: Content) -> some View {
        content.opacity(visible || reduced ? 1 : 0)
            .offset(y: visible || reduced ? 0 : 12)
            .onAppear {
                withAnimation(reduced ? nil : .smooth(duration: 0.38).delay(delay)) { visible = true }
            }
    }
}

struct TouchSurface: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduced
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(Theme.text.opacity(configuration.isPressed ? 0.07 : 0), in: .rect(cornerRadius: 16))
            .scaleEffect(configuration.isPressed && !reduced ? 0.975 : 1)
            .animation(reduced ? nil : .snappy(duration: 0.2), value: configuration.isPressed)
    }
}

struct LinkLight: View {
    let color: Color
    @Environment(\.accessibilityReduceMotion) private var reduced
    var body: some View {
        Circle().fill(color).frame(width: 7, height: 7)
            .background { Circle().fill(color.opacity(0.15)).frame(width: 13, height: 13) }
            .animation(reduced ? nil : .easeOut(duration: 0.3), value: color)
            .padding(.horizontal, 3).accessibilityHidden(true)
    }
}

/// The orbit opens as speech comes in, then turns while the Mac works.
struct SignalHalo: View {
    let listening: Bool
    let working: Bool
    let level: Double
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.scenePhase) private var phase
    private var active: Bool { (working || listening) && !reduced && phase == .active }

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 24.0, paused: !active)) { tick in
            let t = active ? tick.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 6) * .pi / 3 : 0
            let strength = active && listening ? min(1, max(0, level)) : 0
            ZStack {
                RadialGradient(colors: [Theme.glow.opacity(0.35 + 0.3 * strength), .clear],
                               center: .center, startRadius: 24, endRadius: 144)
                    .frame(width: 300, height: 300)
                ForEach(0..<3, id: \.self) { i in
                    let w = CGFloat(166 + 36 * i)
                    let a = t + Double(i) * 2.1
                    ZStack {
                        Ellipse().stroke(Theme.text.opacity(0.16 - Double(i) * 0.035), lineWidth: 0.75)
                        Circle().fill(Theme.text.opacity(0.74)).frame(width: 4, height: 4)
                            .offset(x: w * 0.5 * cos(a), y: 28 * sin(a))
                    }
                    .frame(width: w, height: 56)
                    .rotationEffect(.degrees(Double(i) * 13 - 25))
                    .scaleEffect(1 + 0.18 * strength)
                }
            }
        }
        .allowsHitTesting(false).accessibilityHidden(true)
    }
}
