import Foundation

public enum ButtonKind: String, Codable, Sendable {
    case left, right
}

public struct KeyModifiers: OptionSet, Codable, Sendable, Hashable {
    public let rawValue: UInt8
    public init(rawValue: UInt8) { self.rawValue = rawValue }
    public static let command = KeyModifiers(rawValue: 1 << 0)
    public static let option = KeyModifiers(rawValue: 1 << 1)
    public static let control = KeyModifiers(rawValue: 1 << 2)
    public static let shift = KeyModifiers(rawValue: 1 << 3)
}

/// Mouse and keyboard input from the phone. Coordinates for `moveTo` are normalized 0…1 within the viewed display.
public enum InputEvent: Codable, Sendable, Equatable {
    case moveTo(x: Double, y: Double)
    case moveBy(dx: Double, dy: Double)
    case button(ButtonKind, down: Bool)
    case click(ButtonKind, count: Int)
    case scroll(dx: Double, dy: Double)
    case key(code: UInt16, modifiers: KeyModifiers, down: Bool)
    case text(String)
}
