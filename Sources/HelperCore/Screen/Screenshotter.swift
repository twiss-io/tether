import Foundation
import ScreenCaptureKit
import ImageIO
import UniformTypeIdentifiers

/// One JPEG of the main display (needs Screen Recording permission).
public struct Screenshotter: Screenshotting {
    public init() {}

    public func captureMainDisplayJPEG(width: Int, quality: Double) async throws -> Data {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        guard let display = content.displays.first(where: { $0.displayID == CGMainDisplayID() }) ?? content.displays.first else {
            throw CocoaError(.featureUnsupported)
        }
        let config = SCStreamConfiguration()
        let size = StreamGeometry.size(display: CGSize(width: display.width, height: display.height), maxWidth: width)
        config.width = Int(size.width); config.height = Int(size.height)
        config.showsCursor = true
        let image = try await SCScreenshotManager.captureImage(contentFilter: SCContentFilter(display: display, excludingWindows: []),
                                                               configuration: config)
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else { throw CocoaError(.fileWriteUnknown) }
        CGImageDestinationAddImage(dest, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { throw CocoaError(.fileWriteUnknown) }
        return data as Data
    }
}
