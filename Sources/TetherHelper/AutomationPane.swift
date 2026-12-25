import AppKit
import HelperCore
import SwiftUI
import UniformTypeIdentifiers

struct AutomationPane: View {
    let model: MacModel
    private var controller: AutomationController { model.runtime.automations }
    @State private var editing: AutomationRule?

    var body: some View {
        Form {
            if controller.paused {
                Text("Automations are paused in private mode.").foregroundStyle(.secondary)
            }
            if let problem = controller.problem { Text(problem).foregroundStyle(.red) }
            Section("Daily briefing") {
                HStack {
                    Button("Today") { controller.makeBriefing(.morning) }
                    Button("Tomorrow") { controller.makeBriefing(.evening) }
                    Spacer()
                    Button("Schedule…") { editing = AutomationRule(trigger: .morning) }.disabled(controller.rules.count >= 40)
                }
                if !controller.briefing.isEmpty {
                    Text(controller.briefing).textSelection(.enabled).lineSpacing(4)
                } else {
                    Text("Review calendar events, coding jobs and routines here. Briefings stay on this Mac.").foregroundStyle(.secondary)
                }
            }
            Section {
                if controller.rules.isEmpty {
                    Text("Start with a folder to watch, an app launch or a coding job.").foregroundStyle(.secondary)
                }
                ForEach(controller.rules) { rule in
                    row(rule)
                }
                HStack {
                    Button("Add automation…", systemImage: "plus") { editing = AutomationRule(trigger: .job) }
                    Spacer()
                    Menu("Templates") {
                        Button("Weekday wake briefing") {
                            var rule = AutomationRule(trigger: .wake)
                            rule.days = .weekdays
                            rule.briefingAction = .morning
                            editing = rule
                        }
                        Button("Watch Downloads") {
                            var rule = AutomationRule(trigger: .folder)
                            rule.source = URL.downloadsDirectory.path
                            editing = rule
                        }
                        Button("Alert on a failed coding job") { editing = AutomationRule(trigger: .failure) }
                    }.fixedSize()
                }.disabled(controller.rules.count >= 40)
            } header: {
                Text("Triggers and monitors")
            } footer: {
                Text("Runs while Tether is open and your Mac is awake. File checks run every 15 seconds and page checks every five minutes. The first check sets a baseline. Try saying “Watch my downloads” or “Schedule my morning briefing”.")
            }
        }
        .formStyle(.grouped)
        .disabled(controller.paused)
        .sheet(item: $editing) { rule in
            AutomationEditor(rule: rule) { saved in
                guard controller.update(saved) else {
                    return controller.paused ? "Exit private mode before saving." : controller.problem
                }
                if saved.sendsAlert { MacModel.askForNotifications() }
                return nil
            }
        }
    }

    private func row(_ rule: AutomationRule) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 4) {
                Label(rule.name ?? rule.trigger.rawValue, systemImage: rule.trigger.icon).fontWeight(.semibold)
                if rule.name != nil { Text(rule.trigger.rawValue) }
                if rule.trigger.briefing {
                    Text(rule.time.formatted(date: .omitted, time: .shortened) + " · " + (rule.days ?? .daily).rawValue)
                } else if !rule.source.isEmpty {
                    Text(rule.source).lineLimit(1).truncationMode(.middle)
                    if rule.trigger == .page { Text("“\(rule.phrase)”").lineLimit(1) }
                }
                if !rule.trigger.briefing, let days = rule.days, days != .daily { Text(days.rawValue) }
                Text(rule.steps.joined(separator: " → ")).font(.callout).foregroundStyle(.secondary)
                if rule.enabled, let result = controller.results[rule.id] {
                    Text(result).foregroundStyle(.secondary)
                    if let next = controller.next[rule.id] {
                        Text("Next check around " + next.formatted(date: .omitted, time: .standard)).font(.caption)
                    }
                }
                if let last = rule.lastFire {
                    Text("Last triggered " + last.formatted(date: .abbreviated, time: .shortened)).font(.caption)
                }
            }
            Spacer()
            Button("Edit") { editing = rule }
            Toggle("Enabled", isOn: Binding(get: { rule.enabled }, set: { enabled in
                var updated = rule
                updated.enabled = enabled
                controller.update(updated)
            })).labelsHidden().toggleStyle(.switch)
            Button("Remove", systemImage: "trash", role: .destructive) { controller.update(rule, remove: true) }
                .labelStyle(.iconOnly).buttonStyle(.borderless)
        }
    }
}

extension AutomationRule {
    var time: Date {
        get { Calendar.current.date(bySettingHour: minuteOfDay / 60, minute: minuteOfDay % 60, second: 0, of: Date()) ?? Date() }
        set {
            let cal = Calendar.current
            minuteOfDay = cal.component(.hour, from: newValue) * 60 + cal.component(.minute, from: newValue)
        }
    }
}

private extension AutomationTrigger {
    var icon: String {
        switch self {
        case .morning: "sunrise"
        case .evening: "sunset"
        case .application: "app.dashed"
        case .display: "display"
        case .folder: "folder.badge.plus"
        case .file: "doc"
        case .page: "globe"
        case .job: "checkmark.square"
        case .failure: "exclamationmark.triangle"
        case .wake: "laptopcomputer"
        case .lowBattery: "battery.25percent"
        }
    }
}

private extension AutomationRule {
    var steps: [String] {
        var items: [String] = []
        if let digest { items.append(digest == .morning ? "Today’s briefing" : "Tomorrow’s briefing") }
        if sendsAlert { items.append("Notify me") }
        items += apps.map { "Open " + URL(fileURLWithPath: $0).deletingPathExtension().lastPathComponent }
        return items
    }
}

private struct AutomationEditor: View {
    @State var rule: AutomationRule
    let save: (AutomationRule) -> String?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var error: String?

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Image(systemName: "point.3.connected.trianglepath.dotted").foregroundStyle(.secondary)
                TextField("Name this automation", text: Binding(
                    get: { rule.name ?? "" }, set: { rule.name = String($0.prefix(64)) }
                )).textFieldStyle(.plain).font(.title3.bold())
                Toggle("Enabled", isOn: $rule.enabled).toggleStyle(.switch)
            }.padding(18)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    block("When", rule.trigger.icon) { triggerControls }
                    connector
                    block("Only on", "calendar") {
                        Picker("Run on", selection: Binding(get: { rule.days ?? .daily }, set: { rule.days = $0 })) {
                            ForEach(AutomationDays.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                        }.pickerStyle(.segmented).labelsHidden()
                    }
                    connector
                    block("Then", "bolt.fill") { actionControls }
                }.padding(18)
            }
            Divider()
            VStack(alignment: .leading, spacing: 12) {
                if let problem = error ?? validation {
                    Label(problem, systemImage: "exclamationmark.circle").foregroundStyle(.orange)
                } else {
                    Text(rule.trigger.rawValue + " → " + rule.steps.joined(separator: " → "))
                        .lineLimit(2).font(.callout).foregroundStyle(.secondary)
                }
                HStack {
                    Text(rule.enabled ? "Runs while this Mac is awake and Tether is open." : "Saved as paused.")
                        .font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                    Button("Save") {
                        var saved = rule
                        let name = saved.name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                        saved.name = name.isEmpty ? nil : name
                        if let message = save(saved) { error = message } else { dismiss() }
                    }.keyboardShortcut(.defaultAction).disabled(!rule.isValid)
                }
            }.padding(18)
        }
        .frame(width: 520, height: min(620, (NSScreen.main?.visibleFrame.height ?? 740) - 120))
        .onChange(of: rule) { error = nil }
        .animation(reduceMotion ? nil : .snappy(duration: 0.2), value: rule.apps)
    }

    private func block(_ title: String, _ icon: String, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Label(title, systemImage: icon).font(.headline).foregroundStyle(Color.accentColor)
            content()
        }
        .padding(14).frame(maxWidth: .infinity, alignment: .leading)
        .background(.background, in: RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).stroke(.quaternary))
    }

    private var connector: some View {
        Image(systemName: "arrow.down").foregroundStyle(.secondary).padding(.leading, 16).frame(height: 24)
            .accessibilityHidden(true)
    }

    @ViewBuilder private var triggerControls: some View {
        Picker("Trigger", selection: $rule.trigger) {
            ForEach(AutomationTrigger.allCases, id: \.self) { trigger in
                Label(trigger.rawValue, systemImage: trigger.icon).tag(trigger)
            }
        }
        .labelsHidden().frame(maxWidth: .infinity)
        .onChange(of: rule.trigger) {
            rule.source = ""
            rule.phrase = ""
            rule.lastFire = nil
            rule.minuteOfDay = rule.trigger == .evening ? 1080 : 510
            if rule.trigger.briefing { rule.apps = []; rule.briefingAction = nil }
        }
        if rule.trigger.briefing {
            DatePicker("At", selection: $rule.time, displayedComponents: .hourAndMinute)
        } else if [.file, .folder, .application].contains(rule.trigger) {
            HStack {
                Button("Choose source…") { if let path = choose(rule.trigger) { rule.source = path } }
                Text(rule.source).lineLimit(1).truncationMode(.middle).help(rule.source)
            }
        } else if rule.trigger == .page {
            TextField("Public HTTPS address", text: $rule.source, prompt: Text("https://example.com/news"))
            TextField("Text to watch for", text: $rule.phrase)
            Text("Checks every five minutes for newly appearing text. Use a direct public page without login, query or redirects. Only raw UTF-8 text up to 1 MB is checked.")
                .font(.callout).foregroundStyle(.secondary)
        }
        if rule.trigger == .folder || rule.trigger == .file {
            Text("Checks every 15 seconds. The first check sets a baseline.").foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private var actionControls: some View {
        if rule.trigger.briefing {
            Label(rule.trigger == .morning ? "Prepare today’s briefing" : "Prepare tomorrow’s briefing", systemImage: "newspaper")
        } else {
            Picker("Prepare briefing", selection: $rule.briefingAction) {
                Text("None").tag(nil as AutomationTrigger?)
                Text("Today").tag(AutomationTrigger.morning as AutomationTrigger?)
                Text("Tomorrow").tag(AutomationTrigger.evening as AutomationTrigger?)
            }
        }
        Toggle("Send a silent notification on this Mac", isOn: Binding(
            get: { rule.sendsAlert }, set: { rule.notify = $0 }
        )).toggleStyle(.switch)
        if !rule.trigger.briefing {
            Divider()
            ForEach(Array(rule.apps.enumerated()), id: \.element) { index, path in
                HStack {
                    Text("\(index + 1)").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    Image(nsImage: NSWorkspace.shared.icon(forFile: path)).resizable().frame(width: 24, height: 24)
                    Text("Open " + URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent)
                        .lineLimit(1).help(path)
                    Spacer()
                    Button("Move up", systemImage: "arrow.up") { rule.apps.swapAt(index, index - 1) }.disabled(index == 0)
                    Button("Move down", systemImage: "arrow.down") { rule.apps.swapAt(index, index + 1) }
                        .disabled(index + 1 == rule.apps.count)
                    Button("Remove app", systemImage: "minus.circle") { rule.apps.remove(at: index) }
                }.labelStyle(.iconOnly).buttonStyle(.borderless)
            }
            Button("Add app launch…", systemImage: "plus") {
                guard let path = choose(.application) else { return }
                guard !rule.apps.contains(path) else { error = "This app is already in the list."; return }
                rule.apps.append(path)
            }.disabled(rule.apps.count >= AutomationRule.appLimit)
        }
    }

    private var validation: String? {
        if !rule.hasAction { return "Add an action before saving." }
        if rule.isValid { return nil }
        switch rule.trigger {
        case .application: return rule.source.isEmpty ? "Choose an app to watch." : "Choose a different app for the launch action."
        case .file, .folder: return "Choose a source to watch."
        case .page: return "Enter a public HTTPS address and the text to watch for."
        default: return "Check the selected actions."
        }
    }

    private func choose(_ kind: AutomationTrigger) -> String? {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = kind == .folder
        panel.canChooseFiles = kind != .folder
        if kind == .application {
            panel.allowedContentTypes = [.applicationBundle]
            panel.directoryURL = URL(fileURLWithPath: "/Applications")
        }
        guard panel.runModal() == .OK else { return nil }
        return panel.url?.path
    }
}
