import SwiftUI
import HelperCore

struct SmartMemoryPane: View {
    let model: MacModel
    private var store: MemoryStore { model.runtime.memory }
    @State private var facts: [MemoryStore.Fact] = []
    @State private var category: MemoryStore.Category?
    @State private var query = ""
    @State private var draft: MemoryDraft?
    @State private var clearing = false
    @State private var deleting: MemoryStore.Fact?

    private var matches: [MemoryStore.Fact] {
        let search = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return facts.reversed().filter { entry in
            (category == nil || category == entry.group)
                && (search.isEmpty || entry.text.localizedCaseInsensitiveContains(search))
        }
    }

    var body: some View {
        Form {
            Section {
                HStack {
                    TextField("Search memories", text: $query)
                    Button("Add memory", systemImage: "plus") {
                        draft = MemoryDraft(original: nil, category: category)
                    }
                }
                Picker("Category", selection: $category) {
                    Text("All categories").tag(nil as MemoryStore.Category?)
                    ForEach(MemoryStore.Category.allCases, id: \.self) { group in
                        Text(group.rawValue).tag(Optional(group))
                    }
                }
            } footer: {
                Text("Tether shares up to 80 facts from the requesting device with your selected assistant, prioritising matching project details. Coding agents don’t receive them. Temporary facts expire after 24 hours. Existing chat history is separate.")
            }
            Section {
                if matches.isEmpty {
                    Text(facts.isEmpty ? "Say “Remember that…” or add a memory here." : "No matching memories.")
                        .foregroundStyle(.secondary)
                }
                ForEach(matches) { fact in
                    HStack(spacing: 14) {
                        VStack(alignment: .leading, spacing: 5) {
                            Text(fact.text).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                            HStack {
                                Text(fact.group.rawValue).fontWeight(.medium)
                                Text(fact.phoneOwner.flatMap { model.runtime.devices.name(for: $0) } ?? (fact.phoneOwner == nil ? "This Mac" : "Phone"))
                                if let expires = fact.expires {
                                    Text("Expires \(expires.formatted(date: .abbreviated, time: .shortened))")
                                } else {
                                    Text(fact.added, style: .date)
                                }
                            }
                            .font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("Edit", systemImage: "pencil") { draft = MemoryDraft(original: fact, category: fact.group) }
                        Button("Forget", systemImage: "trash", role: .destructive) { deleting = fact }
                    }
                    .buttonStyle(.borderless).labelStyle(.iconOnly)
                }
            } header: { Text("Memories · \(matches.count) of \(facts.count)") }
            if !facts.isEmpty {
                Button("Forget all \(facts.count) memories…", role: .destructive) { clearing = true }
            }
        }
        .formStyle(.grouped)
        .onAppear(perform: refresh)
        .onReceive(Timer.publish(every: 4, on: .main, in: .common).autoconnect()) { _ in refresh() }
        .sheet(item: $draft, onDismiss: refresh) { entry in
            MemoryEditor(store: store, draft: entry)
        }
        .confirmationDialog("Forget this memory?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), presenting: deleting) { fact in
            Button("Forget", role: .destructive) { store.forget(fact.id); refresh() }
        } message: { fact in Text(fact.text) }
        .confirmationDialog("Forget all memories in every category, including those from paired phones?", isPresented: $clearing) {
            Button("Forget all", role: .destructive) { store.clear(); refresh() }
        }
    }

    private func refresh() {
        let latest = store.facts
        if facts != latest { facts = latest }
    }
}

private struct MemoryDraft: Identifiable {
    let id = UUID()
    var original: MemoryStore.Fact?
    var category: MemoryStore.Category?
    var text: String
    init(original: MemoryStore.Fact?, category: MemoryStore.Category?) {
        self.original = original
        self.category = category
        self.text = original?.text ?? ""
    }
}

private struct MemoryEditor: View {
    let store: MemoryStore
    @State var draft: MemoryDraft
    @State private var failed = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(draft.original == nil ? "New memory" : "Edit memory").font(.title2.bold())
            TextField("What should Tether remember?", text: $draft.text, axis: .vertical)
                .lineLimit(3...6).textFieldStyle(.roundedBorder)
            Picker("Category", selection: $draft.category) {
                Text("Automatic · \(MemoryStore.Category.suggested(for: draft.text).rawValue)").tag(nil as MemoryStore.Category?)
                ForEach(MemoryStore.Category.allCases, id: \.self) { Text($0.rawValue).tag(Optional($0)) }
            }
            if draft.original?.phoneOwner != nil {
                Text("The phone that added this memory can see your changes.").foregroundStyle(.secondary)
            }
            if failed { Text("Couldn’t save. Check for a duplicate or reopen the memory if it changed.").foregroundStyle(.red) }
            HStack {
                Text("\(draft.text.count) / \(MemoryStore.maxLength)").foregroundStyle(.secondary)
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save", action: save).keyboardShortcut(.defaultAction)
                    .disabled(draft.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || draft.text.count > MemoryStore.maxLength)
            }
        }
        .padding(24).frame(width: 440)
    }

    private func save() {
        if let entry = draft.original {
            failed = store.edit(entry, text: draft.text, category: draft.category ?? .suggested(for: draft.text)) == nil
        } else {
            failed = store.add(draft.text, category: draft.category) == nil
        }
        if !failed { dismiss() }
    }
}
