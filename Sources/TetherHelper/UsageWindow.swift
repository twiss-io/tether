import AppKit
import SwiftUI
import RemoteCore
import HelperCore

/// What's been asked this week, how it went, and what it used.
@MainActor
enum UsageWindow {
    private static var window: NSWindow?

    static func show(runtime: HelperRuntime) {
        let w = window ?? NSWindow(contentRect: .zero, styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        w.title = "Usage"
        w.contentViewController = NSHostingController(rootView: UsageView(usage: runtime.usage).frame(minWidth: 440, minHeight: 360))
        w.setContentSize(NSSize(width: 520, height: 560))
        w.isReleasedWhenClosed = false
        w.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        w.center()
        window = w
        NSApp.activate(ignoringOtherApps: true)
        w.makeKeyAndOrderFront(nil)
    }
}

struct UsageView: View {
    init(usage: UsageLog) { self.usage = usage }
    let usage: UsageLog
    @State private var report = UsageReport(requests: 0, worked: 0, failed: 0, instant: 0, costUSD: 0, latest: [])
    @State private var confirming = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 28) {
                stat("\(report.requests)", "requests this week")
                stat("\(report.worked)", "worked")
                stat("\(report.failed)", "failed")
                stat(report.costUSD.formatted(.currency(code: "USD")), "of AI use")
            }
            .padding(20)
            Text("The dollar amount counts Claude only, at its pay-as-you-go prices. On a plan it counts towards your plan instead.")
                .font(.caption).foregroundStyle(.secondary).padding(.horizontal, 20).padding(.bottom, 12)
            List(Array(report.latest.enumerated()), id: \.offset) { _, e in
                HStack(alignment: .firstTextBaseline) {
                    Image(systemName: e.status == .done ? "checkmark.circle.fill" : e.status == .failed ? "xmark.circle.fill" : "minus.circle.fill")
                        .foregroundStyle(e.status == .done ? .green : e.status == .failed ? .red : .secondary)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(e.text).lineLimit(2)
                        Text("\(e.how), \(e.seconds < 1 ? "under a second" : "\(Int(e.seconds.rounded())) seconds")").font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Text(e.at, format: .dateTime.day().month().hour().minute()).font(.caption).foregroundStyle(.secondary)
                }
                .padding(.vertical, 2)
            }
            HStack {
                Text("Kept on this Mac for 90 days.").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Clear…") { confirming = true }
            }
            .padding(14)
        }
        .onAppear { report = usage.report() }
        .onReceive(Timer.publish(every: 3, on: .main, in: .common).autoconnect()) { _ in report = usage.report() }
        .confirmationDialog("Clear your usage history?", isPresented: $confirming) { Button("Clear", role: .destructive) { usage.clear(); report = usage.report() } }
    }

    private func stat(_ value: String, _ label: String) -> some View {
        VStack(alignment: .leading, spacing: 2) { Text(value).font(.title.bold()); Text(label).font(.caption).foregroundStyle(.secondary) }
    }
}
