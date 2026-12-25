import SwiftUI
import RemoteCore

/// The same quick starts on both devices. The caller owns routing and connectivity.
public struct ChatWelcome: View {
    private let backend: Backend
    private let title: String
    private let enabled: Bool
    private let ask: (String) -> Void

    public init(backend: Backend, title: String, enabled: Bool, ask: @escaping (String) -> Void) {
        self.backend = backend
        self.title = title
        self.enabled = enabled
        self.ask = ask
    }

    private var ideas: [(String, String)] {
        backend == .mac
            ? [("calendar", "What's on my calendar today?"), ("doc.text.magnifyingglass", "Find the file I edited yesterday"),
               ("rectangle.split.2x1", "Put Safari on the left and Notes on the right")]
            : [("ladybug", "Find out why the tests are failing"), ("text.book.closed", "Explain what this project does"),
               ("checkmark.seal", "Write tests for the latest change")]
    }

    public var body: some View {
        VStack(spacing: 22) {
            VStack(spacing: 14) {
                OrbitBadge().frame(width: 76, height: 76)
                    .clipShape(.rect(cornerRadius: 18, style: .continuous))
                    .shadow(color: .black.opacity(0.12), radius: 12, y: 6)
                    .accessibilityHidden(true)
                Text(title).font(.system(.title, design: .rounded, weight: .semibold))
                    .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
            }
            VStack(spacing: 0) {
                ForEach(ideas, id: \.0) { symbol, text in
                    if symbol != ideas.first?.0 { Divider().padding(.leading, 58) }
                    Button { ask(text) } label: {
                        HStack(spacing: 12) {
                            Image(systemName: symbol).font(.body.weight(.medium))
                                .foregroundStyle(.orange).frame(width: 32, height: 32)
                                .background(.orange.opacity(0.11), in: .rect(cornerRadius: 10))
                            Text(text).font(.body).multilineTextAlignment(.leading)
                                .fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 0)
                            Image(systemName: "arrow.up.right").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                        }
                        .padding(.vertical, 12).padding(.horizontal, 14).contentShape(.rect)
                    }
                    .buttonStyle(.plain).disabled(!enabled)
                }
            }
            .background(.regularMaterial, in: .rect(cornerRadius: 22))
            .overlay { RoundedRectangle(cornerRadius: 22).strokeBorder(.primary.opacity(0.07)) }
        }
        .frame(maxWidth: 440)
    }
}
