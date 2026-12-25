import Foundation
import CoreGraphics
import RemoteClient

/// Exercise the packaged executable without opening a listener, touching the
/// user's identity or requesting permissions. Safe alongside a running copy.
@MainActor
enum LaunchCheck {
    static func run() -> Int32 {
        guard Bundle.main.bundleIdentifier == "io.tethermac.helper",
              let root = Bundle.main.resourceURL else {
            print("Run --check from the built Tether.app bundle.")
            return 1
        }
        for file in ["remote-hook", "tether-chrome", "tether-tools", "tether-brain"] {
            guard FileManager.default.isExecutableFile(atPath: root.appendingPathComponent(file).path) else {
                print("Missing executable: \(file)")
                return 1
            }
        }
        for file in ["AppIcon.icns", "chrome-extension/icon.png", "chrome-extension/background.js",
                     "chrome-extension/manifest.json"] {
            guard let data = try? Data(contentsOf: root.appendingPathComponent(file)), !data.isEmpty else {
                print("Missing resource: \(file)")
                return 1
            }
        }
        // Keep this usable in SSH and CI sessions without a WindowServer.
        guard let bitmap = CGContext(data: nil, width: 88, height: 88, bitsPerComponent: 8,
                                     bytesPerRow: 88 * 4, space: CGColorSpaceCreateDeviceRGB(),
                                     bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return 1 }
        OrbitMark.draw(in: bitmap, rect: CGRect(x: 0, y: 0, width: 88, height: 88), compact: false)
        guard let pixels = bitmap.data,
              UnsafeRawBufferPointer(start: pixels, count: bitmap.bytesPerRow * bitmap.height).contains(where: { $0 != 0 }) else {
            print("Could not render the app mark.")
            return 1
        }
        print("Tether launched in check mode. Bundled resources and Orbit rendering passed.")
        return 0
    }
}
