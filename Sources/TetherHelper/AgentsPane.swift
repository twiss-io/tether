import SwiftUI
import HelperCore
import RemoteClient
import RemoteCore

/// A draft always pins the target agent and folder independently of the active chat.
/// Reviewing with a different agent opens a fresh session without the other agent's transcript.
private struct JobDraft: Identifiable {
    let id = UUID()
    var backend: Backend = .codex
    var folder = ""
    var task = ""
    var resume: UUID?
}

private extension Backend {
    var agentTitle: String { self == .codex ? "Codex" : "Claude Code" }
}

struct AgentsPane: View {
    let model: MacModel
    @State private var draft: JobDraft?
    @State private var scope = AgentActivity.Scope()
    @State private var filter = AgentActivity.Filter.all
    @State private var live: Set<UUID> = []
    @State private var selected: Set<UUID> = []
    @State private var comparing = false

    private func reset() {
        scope = AgentActivity.Scope()
        filter = .all
    }

    private var comparison: [RequestCard] {
        jobs.filter { selected.contains($0.id) && $0.from == nil && !$0.isRunning }
    }

    private var jobs: [RequestCard] { model.store.agentActivity(live: live).jobs }

    var body: some View {
        let board = model.store.agentActivity(live: live)
        let activity = board.scoped(scope)
        let filtered = activity.filtered(filter, query: "")
        let projects = board.projects
        Form {
            Section {
                let waiting = board.count(.approval)
                if waiting > 0 && (activity.count(.approval) < waiting || filter == .completed || filter == .issues) {
                    Button("Show all waiting jobs (\(waiting))", systemImage: "hand.raised.fill") {
                        reset()
                        filter = .approval
                    }.foregroundStyle(.orange)
                }
                AgentMetrics(activity: activity, selection: $filter)
                HStack {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField("Search jobs, answers or devices", text: $scope.query).textFieldStyle(.plain)
                    if scope != AgentActivity.Scope() || filter != .all {
                        Button("Reset filters", systemImage: "xmark.circle.fill") { reset() }
                            .buttonStyle(.plain).foregroundStyle(.secondary)
                    }
                }
                HStack {
                    Menu {
                        Button("All projects") { scope.folder = nil }
                        Divider()
                        ForEach(projects) { project in
                            let count = project.approvals > 0 ? "\(project.approvals) waiting"
                                : project.active > 0 ? "\(project.active) active" : "\(project.total) jobs"
                            Button("\(project.title) · \(count)") { scope.folder = project.id }
                        }
                    } label: {
                        let title = projects.first { $0.id == scope.folder }?.title ?? scope.folder
                        Label(title ?? "All projects (\(projects.count))", systemImage: "folder")
                            .lineLimit(1).truncationMode(.middle)
                    }.help(scope.folder ?? "Filter by project")
                    Picker("Agent", selection: $scope.backend) {
                        Text("Both agents").tag(Backend?.none)
                        Text("Codex").tag(Backend?.some(.codex))
                        Text("Claude Code").tag(Backend?.some(.claudeCode))
                    }.labelsHidden().fixedSize()
                    Picker("Started", selection: $scope.period) {
                        ForEach(AgentActivity.Period.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }.labelsHidden().fixedSize().help("Active jobs are included regardless of start date.")
                }
                if !selected.isEmpty {
                    HStack {
                        Text("\(comparison.count) of 2 results selected")
                        Spacer()
                        Button("Clear") { selected.removeAll() }
                        Button("Compare results") { comparing = true }.disabled(comparison.count != 2)
                    }
                }
            } header: {
                HStack {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Coding agents").font(.title2.bold()).foregroundStyle(.primary)
                        Text("\(board.count(.active)) of \(RequestCoordinator.maxCodingJobs) active · \(projects.count) projects")
                            .font(.callout).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("New job", systemImage: "plus") {
                        let paths = model.runtime.folders.paths
                        draft = JobDraft(backend: scope.backend ?? .codex, folder: scope.folder ?? paths.first ?? "")
                    }.controlSize(.large).buttonStyle(.borderedProminent)
                }.textCase(nil)
            } footer: {
                Text("One agent per folder at a time. Answer phone requests on the phone that started them.")
            }
            if board.jobs.isEmpty {
                ContentUnavailableView("Start with a project", systemImage: "terminal",
                                       description: Text("Allow a folder in Phones & Folders. Then try “Ask Codex in Tether to run tests” using your folder’s name."))
            } else if filtered.isEmpty {
                ContentUnavailableView {
                    Label("No matching jobs", systemImage: "magnifyingglass")
                } description: {
                    Text("Try a different keyword or filter.")
                } actions: {
                    Button("Show all jobs") { reset() }
                }
            }
            ForEach(filtered) { job in
                Section {
                    if job.from == nil, !job.isRunning {
                        Toggle("Select for comparison", isOn: Binding(get: { selected.contains(job.id) }, set: { value in
                            if value { selected.insert(job.id) } else { selected.remove(job.id) }
                        })).toggleStyle(.checkbox).disabled(selected.count >= 2 && !selected.contains(job.id))
                    }
                    AgentJobRow(model: model, job: job, active: job.isRunning && live.contains(job.id)) { draft = $0 }
                }
            }
        }
        .formStyle(.grouped)
        .onChange(of: board.jobs.map(\.id)) {
            selected.formIntersection(comparison.map(\.id))
        }
        .sheet(item: $draft) { value in JobEditor(model: model, draft: value) }
        .sheet(isPresented: $comparing) {
            AgentComparison(jobs: comparison)
        }
        .task {
            while !Task.isCancelled {
                let ids = Set(await model.runtime.coordinator.runningIds)
                if live != ids { live = ids }
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
            }
        }
    }
}

private struct AgentMetrics: View {
    let activity: AgentActivity
    @Binding var selection: AgentActivity.Filter
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 76), spacing: 6)], spacing: 6) {
            metric(.all, "Total", "square.stack", .secondary)
            metric(.active, "Active", "bolt.fill", .blue)
            metric(.approval, "Waiting", "hand.raised.fill", .orange)
            metric(.completed, "Done", "checkmark.circle.fill", .green)
            metric(.issues, "Issues", "exclamationmark.circle.fill", .red)
        }.padding(.vertical, 4)
    }

    private func metric(_ filter: AgentActivity.Filter, _ title: String, _ symbol: String, _ color: Color) -> some View {
        let count = activity.count(filter)
        let selected = filter == selection
        return Button {
            selection = selected ? .all : filter
        } label: {
            VStack(alignment: .leading, spacing: 5) {
                HStack {
                    Text(count, format: .number).font(.title2.bold().monospacedDigit())
                        .contentTransition(.numericText()).animation(reduceMotion ? nil : .smooth, value: count)
                    Spacer(minLength: 0)
                    Image(systemName: symbol).foregroundStyle(count == 0 ? Color.secondary : color)
                }
                Text(title).font(.caption.weight(.medium)).foregroundStyle(.secondary)
            }.padding(9)
                .background(selected ? Color.accentColor.opacity(0.10) : Color.secondary.opacity(0.06),
                            in: .rect(cornerRadius: 10))
                .overlay(RoundedRectangle(cornerRadius: 10).stroke(selected ? Color.accentColor : .clear))
        }.buttonStyle(.plain).help(filter.rawValue)
            .accessibilityLabel("\(filter.rawValue), \(count)").accessibilityAddTraits(selected ? .isSelected : [])
    }
}

private struct AgentComparison: View {
    let jobs: [RequestCard]
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text("Compare results").font(.title2.bold())
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            HStack(alignment: .top, spacing: 20) {
                ForEach(jobs) { job in
                    ScrollView {
                        VStack(alignment: .leading, spacing: 12) {
                            Text(job.backend.agentTitle).font(.headline)
                            Text(job.folder ?? "").font(.caption).foregroundStyle(.secondary)
                            Text(job.text).fontWeight(.medium)
                            Divider()
                            Text(job.answer ?? "No output.").textSelection(.enabled)
                        }.frame(maxWidth: .infinity, alignment: .leading)
                    }.frame(maxWidth: .infinity)
                }
            }
        }.padding(24).frame(minWidth: 640, idealWidth: 800, minHeight: 400, idealHeight: 530)
    }
}

private struct AgentJobRow: View {
    let model: MacModel
    let job: RequestCard
    let active: Bool
    let compose: (JobDraft) -> Void
    @State private var expanded = false
    @State private var stopping = false

    private var status: String {
        switch job.status {
        case .done: return "Completed"
        case .cancelled: return "Cancelled"
        case .failed: return "Failed"
        case nil: return !active ? "Interrupted" : job.question == nil ? "Running" : "Needs approval"
        }
    }

    private var statusIcon: String {
        switch job.status {
        case .done: "checkmark.circle"
        case .cancelled: "minus.circle"
        case .failed: "exclamationmark.circle"
        case nil: !active ? "pause.circle" : job.question == nil ? "bolt" : "hand.raised"
        }
    }

    private var statusColor: Color {
        if job.status == .failed { return .red }
        if active && job.question != nil { return .orange }
        return active ? .primary : .secondary
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                OrbitBadge(working: active && job.question == nil).frame(width: 22, height: 22).clipShape(.rect(cornerRadius: 6))
                Text(job.backend.agentTitle).bold()
                Label(status, systemImage: statusIcon)
                    .font(.caption.weight(.medium)).foregroundStyle(statusColor)
                    .padding(.horizontal, 8).padding(.vertical, 4)
                    .background(statusColor.opacity(0.09), in: Capsule())
                Spacer()
                if let phone = job.from { Text(phone).lineLimit(1) }
                if active {
                    Text(job.createdAt, style: .timer).monospacedDigit().fixedSize().foregroundStyle(.secondary)
                } else {
                    Text(job.createdAt, style: .relative).foregroundStyle(.secondary)
                }
            }
            Text(job.text).textSelection(.enabled).lineLimit(expanded ? nil : 3)
            if let folder = job.folder {
                Label(folder, systemImage: "folder").font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            }
            if active, let question = job.question {
                approval(question)
            } else if active, let step = job.steps.last {
                Text(step).font(.callout).foregroundStyle(.secondary).lineLimit(2)
            }
            DisclosureGroup("\(job.steps.count) steps and output", isExpanded: $expanded) {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(Array(job.steps.enumerated()), id: \.offset) { i, step in
                        HStack(alignment: .top, spacing: 10) {
                            Text("\(i + 1)").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                                .frame(minWidth: 20, minHeight: 20).background(.quaternary, in: Capsule())
                            Text(step).font(.callout).textSelection(.enabled)
                        }
                    }
                    if !job.steps.isEmpty {
                        Divider().padding(.vertical, 4)
                    }
                    Text(job.answer ?? (job.partial.isEmpty ? "No output yet." : job.partial))
                        .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
            if job.from == nil {
                if active {
                    Button("Stop job", role: .destructive) { stopping = true }
                } else if let folder = job.folder {
                    HStack {
                        Button(job.status == .done ? "Follow up…" : "Retry…") {
                            compose(JobDraft(backend: job.backend, folder: folder, task: job.status == .done ? "" : job.text, resume: job.chat))
                        }
                        let reviewer: Backend = job.backend == .codex ? .claudeCode : .codex
                        Button("Review with \(reviewer.agentTitle)…") {
                            compose(JobDraft(backend: reviewer, folder: folder,
                                task: "Review the current uncommitted changes in this workspace. Report bugs, regressions and missing tests with file locations. Do not modify any files."))
                        }
                    }
                }
            }
        }
        .confirmationDialog("Stop this coding job?", isPresented: $stopping) {
            Button("Stop job", role: .destructive) { model.stop(job.id) }
        } message: { Text("Any changes the agent already made will remain on disk.") }
    }

    @ViewBuilder private func approval(_ question: PendingQuestion) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(question.text).fontWeight(.medium)
            if let detail = question.detail { Text(detail).font(.system(.callout, design: .monospaced)).textSelection(.enabled) }
            if job.from != nil { Text("Answer on the requesting phone.").foregroundStyle(.secondary) }
            else if question.kind == .confirm {
                HStack {
                    Button("Deny") { model.answer(job, question, "n") }
                    Button("Allow") { model.answer(job, question, "y") }
                }
            } else {
                ForEach(Array(question.options.enumerated()), id: \.offset) { i, choice in
                    Button(choice) { model.answer(job, question, String(i)) }
                }
            }
        }
    }
}

private struct JobEditor: View {
    let model: MacModel
    @State var draft: JobDraft
    @State private var starting = false
    @State private var error: String?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(draft.resume == nil ? "New coding job" : "Continue job").font(.title2.bold())
            Picker("Agent", selection: $draft.backend) {
                Text("Codex").tag(Backend.codex)
                Text("Claude Code").tag(Backend.claudeCode)
            }.pickerStyle(.segmented).disabled(draft.resume != nil)
            let paths = model.runtime.folders.paths
            if paths.contains(draft.folder) {
                Picker("Folder", selection: $draft.folder) {
                    ForEach(paths, id: \.self) { Text($0).tag($0) }
                }.disabled(draft.resume != nil)
            } else {
                if !draft.folder.isEmpty {
                    Text(draft.folder).font(.caption).textSelection(.enabled)
                }
                Text("Allow this project in Settings → Phones & Folders before starting a job.").foregroundStyle(.secondary)
            }
            TextField("Describe the coding task", text: $draft.task, axis: .vertical)
                .textFieldStyle(.roundedBorder).lineLimit(4...10)
            Text("The selected agent will have access to this folder. Review your instructions before starting.")
                .foregroundStyle(.secondary)
            if let error { Text(error).foregroundStyle(.red) }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction).disabled(starting)
                Button("Start job") {
                    starting = true
                    let snapshot = draft
                    Task { await start(snapshot) }
                }.buttonStyle(.borderedProminent)
                    .disabled(starting || !paths.contains(draft.folder) || draft.task.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(24).frame(width: 510).interactiveDismissDisabled(starting)
    }

    private func start(_ job: JobDraft) async {
        defer { starting = false }
        let runtime = model.runtime
        guard await runtime.backends[job.backend]?.isAvailable() == true else {
            error = "\(job.backend.agentTitle) isn’t available on this Mac."
            return
        }
        do {
            try await runtime.coordinator.start(id: UUID(), text: job.task.trimmingCharacters(in: .whitespacesAndNewlines),
                                                backend: job.backend, folder: job.folder,
                                                owner: RequestCoordinator.thisMac, chat: job.resume ?? UUID())
            dismiss()
        } catch let reason as CoordinatorError {
            error = HelperServer.describe(reason, job.backend)
        } catch {
            self.error = error.localizedDescription
        }
    }
}
