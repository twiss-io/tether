import Foundation

/// Display-local points from a drag. Keep the original geometry so an unplugged
/// or resized display cannot silently fall back to the main screen.
public struct ScreenArea: Sendable, Equatable {
    public let displayID: UInt32
    private let size: CGSize
    private let local: CGRect

    public init?(displayID: UInt32, size: CGSize, local: CGRect) {
        guard displayID != 0, size.width <= 100_000, size.height <= 100_000,
              size.width > 0, size.height > 0, local.origin.x >= 0, local.origin.y >= 0,
              local.size.width >= 8, local.size.height >= 8,
              local.maxX <= size.width, local.maxY <= size.height else { return nil }
        self.displayID = displayID
        self.size = size
        self.local = local
    }

    public func rect(on id: UInt32, frame: CGRect) -> CGRect? {
        guard displayID == id, frame.size == size else { return nil }
        return local.offsetBy(dx: frame.minX, dy: frame.minY)
    }

    // Plain request suffix keeps old peers decodable. The tool fetches this from
    // the actual request through the hook, never from model-supplied arguments.
    private static let prefix = "\n[Tether area "
    public func request(_ question: String) -> String {
        let q = question.trimmingCharacters(in: .whitespacesAndNewlines)
        let fields = [size.width, size.height, local.minX, local.minY, local.width, local.height]
        return (q.isEmpty ? "Explain this area." : q) + Self.prefix + String(displayID) + " " +
            fields.map { String(Int($0)) }.joined(separator: " ") + "]"
    }

    public init?(request: String) {
        guard request.hasSuffix("]"), let marker = request.range(of: Self.prefix, options: .backwards) else { return nil }
        let fields = request[marker.upperBound...].dropLast().split(separator: " ")
        guard fields.count == 7, let id = UInt32(fields[0]) else { return nil }
        let n = fields.dropFirst().compactMap { UInt32($0).map { CGFloat($0) } }
        guard n.count == 6 else { return nil }
        self.init(displayID: id, size: CGSize(width: n[0], height: n[1]),
                  local: CGRect(x: n[2], y: n[3], width: n[4], height: n[5]))
    }

    public static func visibleText(_ request: String) -> String {
        guard let marker = request.range(of: prefix, options: .backwards), ScreenArea(request: request) != nil else { return request }
        return String(request[..<marker.lowerBound])
    }
}
