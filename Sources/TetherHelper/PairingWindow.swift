import AppKit
import SwiftUI
import Combine
import CoreImage.CIFilterBuiltins
import RemoteCore

/// Shows the one-time pairing QR code.
@MainActor
enum PairingWindow {
    private static var window: NSWindow?
    private static var closing: NSObjectProtocol?

    static func show(runtime: HelperRuntime) {
        let payload = runtime.openPairing()
        let view = PairingView(payload: payload, onClose: { window?.close() },
                               onRefresh: { show(runtime: runtime) },
                               codeIsOpen: { runtime.pairing.isOpen })
        let w = window ?? NSWindow(contentRect: .zero, styleMask: [.titled, .closable], backing: .buffered, defer: false)
        if closing == nil {
            closing = NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: w, queue: .main) { _ in
                MainActor.assumeIsolated { runtime.pairing.close() }
            }
        }
        w.title = "Pair a Phone"
        w.level = .floating      // never lost behind other windows while you scan
        w.contentViewController = NSHostingController(rootView: view)
        w.isReleasedWhenClosed = false
        w.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        w.center()
        window = w
        NSApp.activate(ignoringOtherApps: true)
        w.makeKeyAndOrderFront(nil)
    }

    static func qr(_ text: String) -> NSImage {
        let f = CIFilter.qrCodeGenerator()
        f.message = Data(text.utf8)
        f.correctionLevel = "M"
        guard let out = f.outputImage?.transformed(by: CGAffineTransform(scaleX: 12, y: 12)),
              let cg = CIContext().createCGImage(out, from: out.extent) else { return NSImage() }
        return NSImage(cgImage: cg, size: NSSize(width: out.extent.width / 2, height: out.extent.height / 2))
    }
}

struct PairingView: View {
    let payload: PairingPayload
    let onClose: () -> Void
    let onRefresh: () -> Void
    let codeIsOpen: () -> Bool
    private let expiry = Date().addingTimeInterval(120)
    @State private var remaining = 120
    private let tick = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    var body: some View {
        VStack(spacing: 16) {
            Text("Scan with Tether on your iPhone").font(.headline)
            if payload.host == "127.0.0.1" {
                ContentUnavailableView("Connect to Wi-Fi", systemImage: "wifi.slash",
                    description: Text("No local address found. Join the same network as your phone, then refresh. The link below works only in the simulator."))
                    .frame(height: 230)
            } else if remaining > 0 {
                Image(nsImage: PairingWindow.qr(payload.url.absoluteString))
                    .interpolation(.none).resizable().frame(width: 240, height: 240)
                    .padding(12).background(.white).clipShape(RoundedRectangle(cornerRadius: 12))
                Text("Expires in \(remaining / 60):\(String(format: "%02d", remaining % 60)) · works once")
                    .font(.callout).foregroundStyle(.secondary)
            } else {
                Text("This code was used or expired.").foregroundStyle(.secondary).frame(width: 264, height: 264)
            }
            Text("Your iPhone will show this code: \(PairingCheck.fingerprint(payload.macKey))").font(.callout.monospaced())
            Text("\(payload.macName) at \(payload.host):\(String(payload.port))").font(.caption).foregroundStyle(.tertiary)
            Text("Your phone and this Mac need to be on the same Wi-Fi (or Tailscale) to pair.").font(.caption).foregroundStyle(.secondary)
            HStack {
                Button("Copy pairing link") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(payload.url.absoluteString, forType: .string)
                }
                .disabled(remaining == 0)
                .help("For an iPhone simulator or a phone without a camera: paste the link into the app.")
                Button("Refresh", action: onRefresh)
                    .help("Create a new code and invalidate the previous one.")
                Button("Done", action: onClose).keyboardShortcut(.defaultAction)
            }
        }
        .padding(28)
        .frame(width: 360)
        .onReceive(tick) { _ in
            remaining = codeIsOpen() ? max(0, Int(ceil(expiry.timeIntervalSinceNow))) : 0
        }
    }
}
