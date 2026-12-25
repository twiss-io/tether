import SwiftUI
import RemoteCore
import RemoteClient

/// The Mac is waiting on you. Distinct from everything else in the chat.
struct QuestionCardView: View {
    let question: PendingQuestion
    let answer: (String) -> Void
    @State private var reviewing = false

    /// Long commands are approved only from a full-screen review that starts at the top.
    private var long: Bool { question.detail.map(ApprovalText.needsExpansion) ?? false }

    private var destructive: Bool {
        let text = (question.text + " " + (question.detail ?? "")).lowercased()
        return ["delete", "trash", "remove", "rm ", "send", "buy", "pay", "purchase", "push", "drop", "outside the sandbox", "⚠️"].contains { text.contains($0) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label { Text(question.text).foregroundStyle(Theme.text) } icon: { Image(systemName: "hand.raised.fill").foregroundStyle(Theme.accent) }
                .font(.headline)
            if let detail = question.detail, !detail.isEmpty {
                if long {
                    Button { reviewing = true } label: {
                        Label("Review the full command (\(ApprovalText.displayedLines(detail)) lines)", systemImage: "doc.text.magnifyingglass")
                            .font(.system(.callout).weight(.semibold)).foregroundStyle(Theme.accent)
                    }
                    .accessibilityIdentifier("reviewCommand")
                } else {
                    Text(ApprovalText.visible(detail)).font(Theme.code).foregroundStyle(Theme.text.opacity(0.85))
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(10).frame(maxWidth: .infinity, alignment: .leading)
                        .background(Theme.raised, in: .rect(cornerRadius: 14, style: .continuous))
                        .textSelection(.enabled)
                        .accessibilityIdentifier("questionDetail")
                }
            }
            GlassEffectContainer(spacing: 10) {
                switch question.kind {
                case .confirm:
                    HStack(spacing: 10) {
                        Button { Haptics.tap(); answer("n") } label: { label("Deny") }
                            .buttonStyle(.glass).tint(Theme.text).accessibilityIdentifier("denyButton")
                        Button { Haptics.tap(); if long { reviewing = true } else { answer("y") } } label: { label(long ? "Review to allow" : "Allow") }
                            .buttonStyle(.glassProminent).tint(destructive ? Theme.danger : Theme.emberSolid)
                            .foregroundStyle(destructive ? .white : Theme.onEmber)
                            .accessibilityIdentifier("allowButton")
                    }
                case .pick:
                    VStack(spacing: 8) {
                        ForEach(Array(question.options.enumerated()), id: \.offset) { i, option in
                            Button { Haptics.tap(); answer(String(i)) } label: { label(option) }.buttonStyle(.glass)
                        }
                    }
                }
            }
            .controlSize(.large)
        }
        .padding(18)
        .background(Theme.surface, in: .rect(cornerRadius: 26, style: .continuous))
        .onAppear { Haptics.warning() }
        .sheet(isPresented: $reviewing) {
            CommandReview(question: question) { value in reviewing = false; answer(value) }
        }
    }

    private func label(_ text: String) -> some View {
        Text(text).font(.body.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.8).frame(maxWidth: .infinity)
    }
}

/// The whole command, from the top, with Allow at the very end (you scroll past everything to reach it).
struct CommandReview: View {
    let question: PendingQuestion
    let decide: (String) -> Void

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Text(question.text).font(.system(.headline).weight(.semibold)).foregroundStyle(Theme.text)
                    Text(ApprovalText.visible(question.detail ?? "")).font(Theme.code).foregroundStyle(Theme.text.opacity(0.9))
                        .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                        .accessibilityIdentifier("fullCommand")
                    HStack(spacing: 10) {
                        Button { decide("n") } label: { Text("Deny").frame(maxWidth: .infinity) }.buttonStyle(.glass)
                        Button { decide("y") } label: { Text("Allow").frame(maxWidth: .infinity) }.buttonStyle(.glassProminent).tint(Theme.danger).foregroundStyle(.white)
                            .accessibilityIdentifier("reviewAllow")
                    }
                    .padding(.top, 8)
                }
                .padding(20)
            }
            .controlSize(.large)
            .navigationTitle("Review").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Deny") { decide("n") } } }
        }
    }
}
