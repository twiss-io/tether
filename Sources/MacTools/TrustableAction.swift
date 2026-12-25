import Foundation

/// Only these typed operations may be remembered. Never derive a permission from
/// model-written text, a button label, or a generic confirmation.
public enum TrustableAction: String, Codable, Sendable {
    case mute, pause, scroll

    public var label: String {
        switch self {
        case .mute: "Mute sound"
        case .pause: "Pause music"
        case .scroll: "Scroll"
        }
    }

    public var choice: String {
        switch self {
        case .mute: "Trust mute"
        case .pause: "Trust pause"
        case .scroll: "Trust scrolling"
        }
    }
}

extension InstantCommand {
    public var trustableAction: TrustableAction? {
        switch self {
        case .volume(.mute): .mute
        case .media(.pause): .pause
        case .scroll: .scroll
        default: nil
        }
    }
}
