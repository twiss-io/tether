import Foundation

public enum WindowGeometry {
    public static let minimum = CGSize(width: 760, height: 420)
    public static let initial = CGSize(width: 1040, height: 700)

    public static func fit(_ frame: CGRect, in visible: CGRect) -> CGRect {
        let width = min(visible.width, max(minimum.width, frame.width))
        let oversized = frame.height > visible.height
        let height = min(visible.height, max(minimum.height, oversized ? initial.height : frame.height))
        let x = max(visible.minX, min(frame.minX, visible.maxX - width))
        let y = oversized ? visible.midY - height / 2 : max(visible.minY, min(frame.minY, visible.maxY - height))
        return CGRect(x: x, y: y, width: width, height: height)
    }
}
