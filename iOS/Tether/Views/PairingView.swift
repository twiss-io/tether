import SwiftUI
import RemoteClient
import VisionKit
import AVFoundation

/// First run: scan the code your Mac shows (or paste its link).
struct PairingView: View {
    @Environment(AppModel.self) private var model
    @State private var scanning = false
    @State private var link = ""
    @State private var noCamera = false

    var body: some View {
        ScrollView {
            content
                .padding(24)
                .frame(maxWidth: 520)
                .frame(maxWidth: .infinity)
        }
        .defaultScrollAnchor(.center, for: .alignment)
        .scrollBounceBehavior(.basedOnSize)
        .scrollDismissesKeyboard(.interactively)
        .sheet(isPresented: $scanning) {
            QRScanner { code in
                scanning = false
                if let u = URL(string: code) { model.propose(url: u) }
            }
            .ignoresSafeArea()
        }
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 22) {
            if model.addingMac {
                Button("Cancel") { model.addingMac = false; model.pairingError = nil }
                    .disabled(model.isPairing)
            }
            VStack(spacing: 16) {
                OrbitBadge().frame(width: 76, height: 76).clipShape(.circle).shadow(color: .black.opacity(0.12), radius: 12, y: 5)
                Text("Connect your Mac").font(.system(.largeTitle, design: .rounded, weight: .semibold))
                    .foregroundStyle(Theme.text).accessibilityAddTraits(.isHeader)
            }
            .multilineTextAlignment(.center).frame(maxWidth: .infinity).modifier(Arrival(delay: 0))
            VStack(alignment: .leading, spacing: 18) {
                step(1, "Join the same network", "Use the same Wi-Fi or Tailscale on both devices.")
                step(2, "Open Tether on your Mac", "Select Pair a Phone from the menu bar.")
                step(3, "Scan and compare", "Scan the QR code, check that the codes match, then approve this iPhone on your Mac.")
            }
            .padding(20).background(Theme.surface, in: .rect(cornerRadius: 24))
            .modifier(Arrival(delay: 0.07))
            if let err = model.pairingError {
                Text(err).font(.system(.callout)).foregroundStyle(Theme.accent).fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("pairingError")
                if model.unreachable {
                    Button("Open Settings", systemImage: "gear") {
                        if let u = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(u) }
                    }
                    .buttonStyle(.glass)
                }
            }
            if noCamera {
                Text("Tether needs the camera to scan the code. Allow it in Settings, or paste the link below.")
                    .font(.system(.callout)).foregroundStyle(Theme.accent).fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("cameraError")
                Button("Open Settings", systemImage: "gear") {
                    if let u = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(u) }
                }
                .buttonStyle(.glass)
            }
            Button { Task { await scan() } } label: {
                HStack {
                    if model.isPairing { ProgressView() } else { Image(systemName: "qrcode.viewfinder") }
                    Text(model.isPairing ? "Connecting…" : "Scan pairing code")
                }
                .font(.headline).foregroundStyle(Theme.onEmber).frame(maxWidth: .infinity)
            }
            .buttonStyle(.glassProminent).tint(Theme.text).controlSize(.extraLarge)
            .disabled(model.isPairing || !DataScannerViewController.isSupported)
            .accessibilityIdentifier("scanButton")
            HStack(spacing: 8) {
                TextField("Or paste the pairing link", text: $link)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                    .font(.system(.callout))
                    .padding(.horizontal, 18).frame(height: 52)
                    .glassEffect(.regular.interactive(), in: .capsule)
                    .accessibilityIdentifier("pairLinkField")
                Button("Pair") {
                    if let u = URL(string: link.trimmingCharacters(in: .whitespacesAndNewlines)) {
                        model.propose(url: u)
                    } else {
                        model.pairingError = "Paste the pairing link from your Mac."
                    }
                }
                    .font(.system(.callout).weight(.semibold)).disabled(link.isEmpty || model.isPairing)
            }
        }
    }

    /// Asks for the camera first, so a "no" explains itself instead of opening a blank scanner.
    private func scan() async {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized: noCamera = false; scanning = true
        case .notDetermined:
            let ok = await AVCaptureDevice.requestAccess(for: .video)
            noCamera = !ok; scanning = ok
        default: noCamera = true
        }
    }

    private func step(_ index: Int, _ title: String, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 14) {
            Text(String(index)).font(.subheadline.weight(.semibold))
                .frame(width: 28, height: 28).background(Theme.raised, in: .circle)
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.headline)
                Text(text).font(.subheadline).foregroundStyle(Theme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .foregroundStyle(Theme.text)
        .accessibilityElement(children: .combine)
    }
}

/// VisionKit's live QR scanner.
struct QRScanner: UIViewControllerRepresentable {
    let found: (String) -> Void

    func makeUIViewController(context: Context) -> DataScannerViewController {
        let vc = DataScannerViewController(recognizedDataTypes: [.barcode(symbologies: [.qr])], qualityLevel: .balanced,
                                           isHighlightingEnabled: true)
        vc.delegate = context.coordinator
        try? vc.startScanning()
        return vc
    }

    func updateUIViewController(_ vc: DataScannerViewController, context: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator(found: found) }

    final class Coordinator: NSObject, DataScannerViewControllerDelegate {
        let found: (String) -> Void
        var done = false
        init(found: @escaping (String) -> Void) { self.found = found }
        func dataScanner(_ scanner: DataScannerViewController, didAdd items: [RecognizedItem], allItems: [RecognizedItem]) {
            for case .barcode(let b) in items {
                guard !done, let v = b.payloadStringValue, v.hasPrefix("tether://") else { continue }
                done = true
                scanner.stopScanning()
                found(v)
            }
        }
    }
}
