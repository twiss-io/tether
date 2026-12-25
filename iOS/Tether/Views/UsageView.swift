import SwiftUI
import RemoteCore
import RemoteClient

/// Your last seven days: what you asked, what worked, and what it used.
struct UsageView: View {
    @Environment(AppModel.self) private var model
    @State private var confirming = false

    var body: some View {
        List {
            if let r = model.session.usage {
                Section {
                    LazyVGrid(columns: [GridItem(.flexible(), alignment: .leading), GridItem(.flexible(), alignment: .leading)], spacing: 20) {
                        stat("\(r.requests)", r.requests == 1 ? "request" : "requests")
                        stat("\(r.worked)", "worked")
                        stat("\(r.failed)", "didn't work")
                        stat(r.costUSD.formatted(.currency(code: "USD")), "of AI use")
                    }
                    .padding(.vertical, 8)
                } footer: {
                    Text("The last 7 days. The dollar amount counts Claude only, at its pay-as-you-go prices. On a plan it counts towards your plan instead.")
                }
                Section("Latest") {
                    ForEach(Array(r.latest.enumerated()), id: \.offset) { _, e in
                        HStack(alignment: .firstTextBaseline, spacing: 12) {
                            Image(systemName: e.status == .done ? "checkmark.circle.fill" : e.status == .failed ? "xmark.circle.fill" : "minus.circle.fill")
                                .foregroundStyle(e.status == .done ? Theme.good : e.status == .failed ? Theme.danger : Theme.secondary)
                                .accessibilityLabel(e.status == .done ? "Worked" : e.status == .failed ? "Didn't work" : "Stopped")
                            VStack(alignment: .leading, spacing: 2) {
                                Text(e.text).foregroundStyle(Theme.text).lineLimit(2)
                                Text("\(e.how), \(e.seconds < 1 ? "under a second" : "\(Int(e.seconds.rounded())) seconds")").font(.footnote).foregroundStyle(Theme.secondary)
                            }
                        }
                    }
                    if r.latest.isEmpty { Text("Nothing yet.").foregroundStyle(Theme.secondary) }
                }
                Section { Button("Clear usage history", role: .destructive) { confirming = true } } footer: { Text("Kept on your Mac for 90 days. Nobody else sees it.") }
            } else {
                Text(model.session.state == .connected ? "Loading…" : "Connect to your Mac to see this.").foregroundStyle(Theme.secondary)
            }
        }
        .scrollContentBackground(.hidden)
        .background { Backdrop() }
        .navigationTitle("Usage")
        .task { await model.session.send(.usage) }
        .confirmationDialog("Clear your usage history?", isPresented: $confirming, titleVisibility: .visible) {
            Button("Clear", role: .destructive) { Task { await model.session.send(.clearUsage) } }
        }
    }

    private func stat(_ value: String, _ label: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(value).font(.title.bold()).foregroundStyle(Theme.text)
            Text(label).font(.footnote).foregroundStyle(Theme.secondary)
        }
        .accessibilityElement(children: .combine)
    }
}
