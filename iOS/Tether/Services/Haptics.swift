import UIKit

@MainActor
enum Haptics {
    static func press() { UIImpactFeedbackGenerator(style: .medium).impactOccurred() }
    static func release() { UIImpactFeedbackGenerator(style: .light).impactOccurred() }
    static func tap() { UIImpactFeedbackGenerator(style: .soft).impactOccurred() }
    static func success() { UINotificationFeedbackGenerator().notificationOccurred(.success) }
    static func warning() { UINotificationFeedbackGenerator().notificationOccurred(.warning) }
}
