import SwiftUI
import RemoteCore

/// Special keys and a text field that types on the Mac.
struct KeyboardBar: View {
    let send: ([InputEvent]) -> Void
    @State private var text = ""
    @State private var command = false
    @FocusState private var focused: Bool

    var body: some View {
        VStack(spacing: 8) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    toggle("⌘", on: $command)
                    key("esc", 53); key("tab", 48); key("←", 123); key("↓", 125); key("↑", 126); key("→", 124)
                    key("⌫", 51); key("return", 36)
                    if command { key("⌘C", 8, mods: .command); key("⌘V", 9, mods: .command); key("⌘Tab", 48, mods: .command); key("⌘W", 13, mods: .command) }
                }
                .padding(.horizontal, 12)
            }
            HStack(spacing: 8) {
                TextField("Type on your Mac", text: $text)
                    .focused($focused).textInputAutocapitalization(.never).autocorrectionDisabled()
                    .submitLabel(.send).onSubmit(sendText)
                    .font(.system(.body))
                    .padding(.horizontal, 14).padding(.vertical, 10)
                    .background(Theme.surface, in: Capsule())
                Button("Send", action: sendText).font(.system(.body).weight(.semibold)).disabled(text.isEmpty)
            }
            .padding(.horizontal, 12)
        }
        .padding(.vertical, 10)
        .glassEffect(.regular, in: .rect(cornerRadius: 30)).padding(.horizontal, 12)
    }

    private func sendText() {
        guard !text.isEmpty else { return }
        send([.text(text)]); text = ""
    }

    private func key(_ title: String, _ code: UInt16, mods: KeyModifiers = []) -> some View {
        Button {
            Haptics.tap()
            let m = mods.union(command ? [.command] : [])
            send([.key(code: code, modifiers: m, down: true), .key(code: code, modifiers: m, down: false)])
            if command && mods.isEmpty { command = false }
        } label: {
            Text(title).font(.system(.callout).weight(.medium)).foregroundStyle(Theme.text)
                .padding(.horizontal, 12).frame(height: 36).background(Theme.raised, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
    }

    private func toggle(_ title: String, on: Binding<Bool>) -> some View {
        Button { on.wrappedValue.toggle() } label: {
            Text(title).font(.system(.callout).weight(.semibold)).foregroundStyle(on.wrappedValue ? Theme.onEmber : Theme.text)
                .padding(.horizontal, 12).frame(height: 36)
                .background(on.wrappedValue ? Theme.emberSolid : Theme.raised, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
    }
}
