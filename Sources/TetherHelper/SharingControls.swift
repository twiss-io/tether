import SwiftUI
import HelperCore

struct SharingControls: View {
    let phone: Data
    @State private var access = SharedAccess()
    @State private var problem: String?
    var body: some View {
        DisclosureGroup("Files, clipboard & automations") {
            HStack {
                Text(access.folder ?? "No shared folder").lineLimit(1).truncationMode(.middle)
                Spacer()
                Button("Choose folder…") {
                    let panel = NSOpenPanel()
                    panel.canChooseDirectories = true
                    panel.canChooseFiles = false
                    panel.prompt = "Share with phone"
                    if panel.runModal() == .OK, let url = panel.url {
                        do { try access.select(url); problem = nil }
                        catch { problem = error.localizedDescription }
                    }
                }
                if access.folder != nil {
                    Button("Stop sharing") { try? access.select(nil) }
                }
            }
            if let problem { Text(problem).foregroundStyle(.red) }
            Text("This phone can browse and download files in this folder and its subfolders. Choose a dedicated folder.").font(.caption).foregroundStyle(.secondary)
            Toggle("Allow new uploads without replacing existing files", isOn: $access.uploads).disabled(access.folder == nil)
            Toggle("Allow viewing and managing automations", isOn: Binding(
                get: { access.manageRules == true }, set: { access.manageRules = $0 }
            ))
            Text("This phone can pause or enable existing rules, including app launches, and add Mac alerts.").font(.caption).foregroundStyle(.secondary)
            Toggle("Allow clipboard text in both directions", isOn: $access.clipboard)
            Text("This phone can read or replace Mac clipboard text, including sensitive text, on request.").font(.caption).foregroundStyle(.secondary)
        }
        .onAppear { access = SharedAccess.load(phone) }
        .onChange(of: access) { _, value in value.save(phone) }
    }
}
