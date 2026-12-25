import SwiftUI
import RemoteCore
import RemoteClient

/// One exchange: your message on the right, your Mac's reply on the left.
struct MessageView: View {
    @Environment(AppModel.self) private var model
    let card: RequestCard
    var edit: (String) -> Void = { _ in }
    @State private var stepsOpen = false
    @State private var showShot = false
    @Namespace private var zoom

    var body: some View {
        VStack(spacing: 16) {
            HStack {
                Spacer(minLength: 52)
                VStack(alignment: .trailing, spacing: 5) {
                    if let origin = card.from {
                        Label(origin, systemImage: "macbook").font(.caption).foregroundStyle(Theme.secondary)
                    }
                    Text(card.text).font(.body).foregroundStyle(Theme.text)
                        .padding(.horizontal, 17).padding(.vertical, 12)
                        .background(Theme.raised, in: UnevenRoundedRectangle(cornerRadii: .init(topLeading: 24, bottomLeading: 24, bottomTrailing: 7, topTrailing: 24), style: .continuous))
                        .contextMenu {
                            Button("Copy", systemImage: "doc.on.doc") { UIPasteboard.general.string = card.text }
                            Button("Edit and ask again", systemImage: "pencil") { edit(card.text) }
                        }
                }
            }
            HStack(spacing: 0) {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 7) {
                        OrbitBadge(working: card.isRunning && card.question == nil).frame(width: 22, height: 22)
                            .clipShape(.rect(cornerRadius: 5)).accessibilityHidden(true)
                        Text("Tether").font(.subheadline.weight(.semibold)).foregroundStyle(Theme.text)
                        Text(card.createdAt, format: .dateTime.hour().minute()).font(.caption).foregroundStyle(Theme.secondary)
                    }
                    reply
                }
                Spacer(minLength: 24)
            }
        }
    }

    @ViewBuilder private var reply: some View {
        if card.isRunning, card.question == nil {
            TypingBubble(text: card.partial.isEmpty ? card.steps.last : card.partial)
        } else if !card.steps.isEmpty { steps }
        if let q = card.question {
            QuestionCardView(question: q) { value in Task { await model.session.answer(card.id, questionId: q.id, value: value) } }
                .id(q.id)
        } else if let note = card.closedNote {
            Label(note, systemImage: note == "Allowed" ? "checkmark.circle.fill" : "xmark.circle.fill")
                .font(.footnote).foregroundStyle(note == "Allowed" ? Theme.good : Theme.secondary).padding(.horizontal, 6)
        }
        if let answer = card.answer {
            AnswerView(text: answer)
                .padding(.horizontal, 17).padding(.vertical, 13)
                .background(Theme.surface, in: UnevenRoundedRectangle(cornerRadii: .init(topLeading: 24, bottomLeading: 7, bottomTrailing: 24, topTrailing: 24), style: .continuous))
                .contextMenu { Button("Copy", systemImage: "doc.on.doc") { UIPasteboard.general.string = answer } }
        }
        if let jpeg = card.screenshot, let img = UIImage(data: jpeg) { picture(img) }
        if card.status == .failed || card.status == .cancelled {
            Button("Try again", systemImage: "arrow.clockwise") { Task { await model.retry(card) } }
                .font(.footnote.weight(.semibold)).buttonStyle(.glass).disabled(model.store.activeRequestId != nil || model.session.state != .connected)
        }

    }

    private var steps: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button { withAnimation(.snappy) { stepsOpen.toggle() } } label: {
                HStack(spacing: 5) {
                    Text("\(card.steps.count) step\(card.steps.count == 1 ? "" : "s")")
                    Image(systemName: "chevron.right").font(.caption2.weight(.bold)).rotationEffect(.degrees(stepsOpen ? 90 : 0))
                }
                .font(.footnote.weight(.medium)).foregroundStyle(Theme.secondary)
            }
            if stepsOpen {
                ForEach(Array(card.steps.suffix(50).enumerated()), id: \.offset) { _, s in
                    Text(s).font(.footnote).foregroundStyle(Theme.secondary).lineLimit(2)
                }
            }
        }
        .padding(.horizontal, 6)
    }

    private func picture(_ img: UIImage) -> some View {
        Button { showShot = true } label: {
            Image(uiImage: img).resizable().scaledToFit()
                .clipShape(.rect(cornerRadius: 22, style: .continuous))
                .overlay { RoundedRectangle(cornerRadius: 22, style: .continuous).strokeBorder(Theme.text.opacity(0.1)) }
                .matchedTransitionSource(id: card.id, in: zoom)
        }
        .buttonStyle(.plain)
        .frame(maxWidth: 520)
        .accessibilityLabel("Picture of your Mac's screen")
        .accessibilityIdentifier("screenshot")
        .fullScreenCover(isPresented: $showShot) {
            ScreenshotViewer(image: img).navigationTransition(.zoom(sourceID: card.id, in: zoom))
        }
    }
}

/// Your Mac is working: three dots, and what it's doing.
struct TypingBubble: View {
    let text: String?
    @State private var on = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 12) {
            HStack(spacing: 5) {
                ForEach(0..<3) { i in
                    Circle().fill(Theme.emberSolid).frame(width: 8, height: 8)
                        .opacity(on || reduceMotion ? 1 : 0.3).offset(y: on && !reduceMotion ? -3 : 0)
                        .animation(reduceMotion ? nil : .easeInOut(duration: 0.5).repeatForever().delay(Double(i) * 0.15), value: on)
                }
            }
            if let text { Text(text).font(.subheadline).foregroundStyle(Theme.secondary).lineLimit(8).contentTransition(.opacity) }
        }
        .padding(.horizontal, 18).frame(minHeight: 46)
        .background(Theme.surface, in: UnevenRoundedRectangle(cornerRadii: .init(topLeading: 24, bottomLeading: 7, bottomTrailing: 24, topTrailing: 24), style: .continuous))
        .onAppear { on = true }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Working. \(text ?? "")")
    }
}

/// An answer: prose with light Markdown, code in its own block. Nothing is lost or reformatted inside code.
struct AnswerView: View {
    let text: String

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(Array(AnswerFormatter.blocks(text).enumerated()), id: \.offset) { _, block in
                switch block {
                case .text(let t):
                    Text(markdown(t)).font(.body).foregroundStyle(Theme.text)
                        .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("answer")
                case .code(let c):
                    ScrollView(.horizontal, showsIndicators: false) {
                        Text(c).font(Theme.code).foregroundStyle(Theme.text).textSelection(.enabled).padding(12)
                    }
                    .background(Theme.raised, in: .rect(cornerRadius: 14, style: .continuous))
                }
            }
        }
    }

    private func markdown(_ t: String) -> AttributedString {
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        return (try? AttributedString(markdown: AnswerFormatter.escapedMarkdown(t), options: options)) ?? AttributedString(t)
    }
}

struct ScreenshotViewer: View {
    let image: UIImage
    @Environment(\.dismiss) private var dismiss
    @State private var scale: CGFloat = 1

    var body: some View {
        ZStack(alignment: .topTrailing) {
            Color.black.ignoresSafeArea()
            Image(uiImage: image).resizable().scaledToFit().scaleEffect(scale).frame(maxWidth: .infinity, maxHeight: .infinity)
                .gesture(MagnifyGesture().onChanged { scale = max(1, $0.magnification) }.onEnded { _ in withAnimation { scale = 1 } })
            Button("Close", systemImage: "xmark") { dismiss() }.labelStyle(.iconOnly).buttonStyle(.glass).controlSize(.large).padding()
        }
        .environment(\.colorScheme, .dark)
    }
}
