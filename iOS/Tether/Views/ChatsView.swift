import SwiftUI
import RemoteCore
import RemoteClient

/// Every chat, searchable by anything said in it.
struct ChatsView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduced
    @State private var query = ""
    @State private var collection: ChatFolder = .inbox
    @State private var renaming: UUID?
    @State private var newTitle = ""


    var body: some View {
        NavigationStack {
            let chats = model.store.listed(in: collection, query: query)
            List {
                let jobs = model.store.cards.filter(\.isRunning)
                if collection == .inbox, !jobs.isEmpty, query.isEmpty {
                    Section("Running now") { ForEach(jobs) { job($0) } }
                }
                ForEach(sections(chats), id: \.0) { title, chats in
                    Section(title) {
                        ForEach(chats) { chat in
                            Button {
                                if collection == .trash {
                                    model.store.edit(chat.id, .trash, "0")
                                    collection = chat.isArchived ? .archive : .inbox
                                } else { model.open(chat); dismiss() }
                            } label: { row(chat) }
                                .contextMenu {
                                    ChatActions(store: model.store, chat: chat, folder: collection) {
                                        newTitle = chat.title
                                        renaming = chat.id
                                    }
                                }
                                .listRowBackground(chat.id == model.store.currentChat ? Theme.emberSolid.opacity(0.08) : Theme.surface)
                                .swipeActions(allowsFullSwipe: false) {
                                    if collection == .trash {
                                        Button("Restore", systemImage: "arrow.uturn.backward") { model.store.edit(chat.id, .trash, "0") }
                                    } else {
                                        Button("Trash", systemImage: "trash", role: .destructive) { model.store.edit(chat.id, .trash, "1") }.disabled(chat.isRunning)
                                        Button(chat.isArchived ? "Unarchive" : "Archive", systemImage: "archivebox") {
                                            model.store.edit(chat.id, .archive, chat.isArchived ? "0" : "1")
                                        }
                                    }
                                }
                        }
                    }
                }
            }
            .animation(reduced ? nil : .smooth(duration: 0.22), value: collection)
            .sensoryFeedback(.selection, trigger: collection)
            .overlay {
                if chats.isEmpty && !(collection == .inbox && query.isEmpty && model.store.cards.contains(where: \.isRunning)) {
                    if collection != .inbox { ContentUnavailableView("No conversations here", systemImage: collection.symbol) }
                    else if query.isEmpty { ContentUnavailableView("No chats yet", systemImage: "bubble.left.and.bubble.right", description: Text("Ask your Mac for something and it will show up here.")) }
                    else { ContentUnavailableView.search(text: query) }
                }
            }
            .scrollContentBackground(.hidden)
            .background { Backdrop() }
            .searchable(text: $query, prompt: "Search your chats")
            .alert("Rename conversation", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
                TextField("Title", text: $newTitle)
                Button("Save") {
                    if let renaming { model.store.edit(renaming, .title, String(newTitle.prefix(100))) }
                }
                Button("Cancel", role: .cancel) {}
            } message: { Text("Leave the title blank to use the first message.") }
            .navigationTitle(collection.rawValue)
            .safeAreaInset(edge: .top) {
                Picker("Conversations", selection: $collection) {
                    ForEach(ChatFolder.allCases) { item in Text(item.rawValue).tag(item) }
                }.pickerStyle(.segmented).padding(.horizontal).padding(.bottom, 6)
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Close", systemImage: "xmark") { dismiss() }.tint(Theme.text) }
                ToolbarItem(placement: .topBarTrailing) {
                    NavigationLink {
                        PhoneAgentDashboard { chat in model.open(chat); dismiss() }
                    } label: {
                        Label("Coding agents", systemImage: "terminal")
                    }.tint(Theme.text).accessibilityIdentifier("agentDashboard")
                }
                ToolbarItem(placement: .primaryAction) { Button("New chat", systemImage: "square.and.pencil") { model.newChat(); dismiss() }.tint(Theme.text) }
            }
        }
    }

    private func job(_ card: RequestCard) -> some View {
        HStack(spacing: 14) {
            ProgressView().frame(width: 40)
            VStack(alignment: .leading, spacing: 3) {
                Text(card.text).font(.body.weight(.semibold)).foregroundStyle(Theme.text).lineLimit(1)
                Text(card.question != nil ? "Needs your answer" : card.steps.last ?? "Starting…").font(.subheadline)
                    .foregroundStyle(card.question != nil ? Theme.accent : Theme.secondary).lineLimit(1)
            }
            Spacer(minLength: 8)
            Button("Stop", systemImage: "stop.fill") { Haptics.tap(); Task { await model.session.cancel(card.id) } }
                .labelStyle(.iconOnly).buttonStyle(.glass).accessibilityIdentifier("stopJob")
        }
        .contentShape(.rect)
        .onTapGesture { if let chat = model.store.chats.first(where: { $0.id == card.chat }) { model.open(chat); dismiss() } }
        .listRowBackground(Theme.surface)
        .padding(.vertical, 4)
    }

    private func row(_ chat: Chat) -> some View {
        HStack(spacing: 14) {
            Image(systemName: chat.backend.symbol).font(.body.weight(.semibold)).foregroundStyle(Theme.accent)
                .frame(width: 40, height: 40).background(Theme.emberSolid.opacity(0.12), in: .rect(cornerRadius: 12))
            VStack(alignment: .leading, spacing: 3) {
                Text(chat.title).font(.body.weight(.semibold)).foregroundStyle(Theme.text).lineLimit(1)
                Text(chat.isRunning ? "Working…" : chat.preview).font(.subheadline).foregroundStyle(Theme.secondary).lineLimit(1)
            }
            Spacer(minLength: 8)
            if collection == .trash { Image(systemName: "arrow.uturn.backward").accessibilityLabel("Restore") }
            if chat.isPinned { Image(systemName: "pin.fill").font(.caption).foregroundStyle(Theme.secondary).accessibilityLabel("Pinned") }
            Text(chat.date, format: Calendar.current.isDateInToday(chat.date) ? .dateTime.hour().minute() : .dateTime.day().month())
                .font(.caption).foregroundStyle(Theme.secondary)
        }
        .padding(.vertical, 4)
    }

    private func sections(_ chats: [Chat]) -> [(String, [Chat])] {
        let cal = Calendar.current
        let groups = Dictionary(grouping: chats) { $0.isPinned ? "Pinned" : cal.isDateInToday($0.date) ? "Today" : cal.isDateInYesterday($0.date) ? "Yesterday" : "Earlier" }
        return ["Pinned", "Today", "Yesterday", "Earlier"].compactMap { t in groups[t].map { (t, $0) } }
    }
}

/// This phone can review its own coding jobs only. Approvals stay in the original chat.
struct PhoneAgentDashboard: View {
    @Environment(AppModel.self) private var model
    @State private var scope = AgentActivity.Scope()
    @State private var filter = AgentActivity.Filter.all
    @State private var stopID: UUID?
    let open: (Chat) -> Void

    private var online: Bool { model.session.state == .connected }

    var body: some View {
        let live = Set(model.session.status?.runningIds ?? model.store.running)
        let board = model.store.agentActivity(live: live)
        let activity = board.scoped(scope)
        let jobs = activity.filtered(filter, query: "")
        List {
            Section {
                if !online {
                    Label("Offline · Showing last known status", systemImage: "wifi.slash").font(.subheadline)
                }
                HStack(spacing: 6) {
                    metric(.active, "Active", activity, .blue)
                    metric(.approval, "Waiting", activity, .orange)
                    metric(.completed, "Done", activity, .green)
                    metric(.issues, "Issues", activity, .red)
                }.listRowInsets(EdgeInsets()).listRowBackground(Color.clear)
                Picker("Project", selection: $scope.folder) {
                    Text("All projects").tag(String?.none)
                    ForEach(board.projects) { project in
                        Text(project.title).tag(String?.some(project.id))
                    }
                }
                Picker("Agent", selection: $scope.backend) {
                    Text("Both agents").tag(Backend?.none)
                    Text("Codex").tag(Backend?.some(.codex))
                    Text("Claude Code").tag(Backend?.some(.claudeCode))
                }
                Picker("Started", selection: $scope.period) {
                    ForEach(AgentActivity.Period.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                if scope != AgentActivity.Scope() || filter != .all {
                    Button("Reset filters") { scope = AgentActivity.Scope(); filter = .all }
                }
            } footer: {
                Text("Only coding jobs started on this iPhone appear here. Date filters include active jobs.")
            }
            Section("\(filter.rawValue) · \(jobs.count)") {
                if board.jobs.isEmpty {
                    ContentUnavailableView("No coding jobs yet", systemImage: "terminal",
                        description: Text("Choose Codex or Claude Code in a new chat and select a folder on your Mac."))
                } else if jobs.isEmpty {
                    Text("No jobs match these filters.").foregroundStyle(.secondary)
                }
                ForEach(jobs) { card in
                    row(card, active: card.isRunning && live.contains(card.id))
                }
            }
        }
        .navigationTitle("Coding agents")
        .navigationBarTitleDisplayMode(.inline)
        .scrollContentBackground(.hidden)
        .background { Backdrop() }
        .searchable(text: $scope.query, prompt: "Search tasks and results")
        .sensoryFeedback(.selection, trigger: filter)
        .confirmationDialog("Stop this job?", isPresented: Binding(get: { stopID != nil }, set: { if !$0 { stopID = nil } }), presenting: stopID) { id in
            Button("Stop job", role: .destructive) {
                guard online, model.store.running.contains(id) else { return }
                Task { await model.session.cancel(id) }
            }
        } message: { _ in Text("Changes already made will remain on your Mac.") }
    }

    private func metric(_ item: AgentActivity.Filter, _ title: String, _ activity: AgentActivity, _ color: Color) -> some View {
        let selected = filter == item
        let count = activity.count(item)
        return Button {
            filter = selected ? .all : item
        } label: {
            VStack(spacing: 5) {
                Text(count, format: .number).font(.title2.bold().monospacedDigit())
                Text(title).font(.caption.weight(.medium)).lineLimit(1).minimumScaleFactor(0.8)
            }
            .frame(maxWidth: .infinity).padding(.vertical, 12)
            .foregroundStyle(Theme.text)
            .background(selected ? color.opacity(0.15) : Theme.surface, in: .rect(cornerRadius: 16))
            .overlay(RoundedRectangle(cornerRadius: 16).stroke(selected ? color : .clear))
        }.buttonStyle(.plain).accessibilityLabel("\(item.rawValue), \(count)")
            .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func row(_ card: RequestCard, active: Bool) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label(card.backend.title, systemImage: card.backend.symbol).font(.subheadline.bold())
                Spacer()
                Text(card.createdAt, style: .relative).font(.caption).foregroundStyle(.secondary)
            }
            if let path = card.folder {
                Text(path).font(.caption).lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary)
            }
            Text(card.text).font(.body.weight(.medium)).lineLimit(3)
            Text("\(status(card, active: active)) · \(card.steps.count) steps")
                .font(.caption.bold()).foregroundStyle(active && card.question != nil ? Color.orange : Theme.secondary)
            if let preview = card.question?.text ?? card.answer ?? card.steps.last {
                Text(preview).lineLimit(2).font(.subheadline).foregroundStyle(.secondary)
            }
            HStack {
                Button(active && card.question != nil ? "Review in chat" : "Open chat") {
                    if let chat = model.store.chats.first(where: { $0.id == card.chat }) { open(chat) }
                }.buttonStyle(.glass)
                if active {
                    Spacer()
                    Button("Stop", role: .destructive) { stopID = card.id }.buttonStyle(.glass).disabled(!online)
                }
            }
        }.padding(.vertical, 6).listRowBackground(Theme.surface)
    }

    private func status(_ card: RequestCard, active: Bool) -> String {
        switch card.status {
        case .done: "Completed"
        case .cancelled: "Cancelled"
        case .failed: "Failed"
        case nil: !active ? "Interrupted" : card.question == nil ? "Running" : "Needs approval"
        }
    }
}
