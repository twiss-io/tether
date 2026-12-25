import SwiftUI
import RemoteCore
import RemoteClient

/// What this iPhone asked Tether to remember, kept on the Mac. Swipe to forget one.
struct MemoryView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        List {
            if let facts = model.session.memories {
                Section {
                    ForEach(facts.reversed()) { f in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(f.text).foregroundStyle(Theme.text)
                            Text(f.added.formatted(date: .abbreviated, time: .omitted)).font(.footnote).foregroundStyle(Theme.secondary)
                        }
                        .swipeActions {
                            Button("Forget", role: .destructive) { Task { await model.session.send(.forget(f.id)) } }
                        }
                        .accessibilityIdentifier("memoryFact")
                    }
                    if facts.isEmpty { Text("Nothing yet.").foregroundStyle(Theme.secondary) }
                } footer: {
                    Text("What you asked Tether to remember from this iPhone. Swipe left to forget one. Everything Tether remembers, including what you added on the Mac, is in Tether's window on your Mac.")
                }
            } else {
                Text(model.session.state == .connected ? "Loading…" : "Connect to your Mac to see this.").foregroundStyle(Theme.secondary)
            }
        }
        .scrollContentBackground(.hidden)
        .background { Backdrop() }
        .navigationTitle("Memory")
        .task { await model.session.send(.memories) }
    }
}
