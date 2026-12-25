import SwiftUI
import HelperCore
import MacTools

struct TrustedActionsSection: View {
    let runtime: HelperRuntime
    @AppStorage(TrustedActions.storageKey) private var saved = Data()

    var body: some View {
        Section("Trusted actions") {
            Text("With Ask before acting on, choose Trust when prompted to skip future checks for scrolling, muting or pausing music on that device. Exceptions expire after 30 days. Routines cannot use them.")
                .font(.callout).foregroundStyle(.secondary)
            let grants = TrustedActions.active(in: saved)
            if grants.isEmpty {
                Text("No saved approvals").foregroundStyle(.secondary)
            }
            ForEach(grants) { grant in
                HStack {
                    VStack(alignment: .leading) {
                        Text(grant.action.label)
                        let name = grant.owner == RequestCoordinator.thisMac ? "This Mac" : runtime.devices.name(for: grant.owner) ?? "Unpaired phone"
                        Text("\(name) · Expires \(grant.expires.formatted(date: .abbreviated, time: .shortened))")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Revoke", role: .destructive) {
                        TrustedActions.shared.revoke(owner: grant.owner, action: grant.action)
                    }
                }
            }
        }
    }
}
