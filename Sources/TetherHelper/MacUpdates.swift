import AppKit
import SwiftUI
import HelperCore
#if TETHER_SPARKLE
import Sparkle
#endif

@MainActor
final class MacUpdates {
    let checker = MacUpdateChecker()

    #if TETHER_SPARKLE
    // The app handles discovery. Sparkle only runs when the user asks to install.
    private lazy var controller = SPUStandardUpdaterController(
        startingUpdater: true, updaterDelegate: nil, userDriverDelegate: nil)
    #endif

    var canInstall: Bool {
        #if TETHER_SPARKLE
        checker.available?.hasAppcast == true
        #else
        false
        #endif
    }

    func performUpdate() {
        guard let release = checker.available else { return }
        #if TETHER_SPARKLE
        if canInstall {
            NSApp.activate(ignoringOtherApps: true)
            if controller.updater.canCheckForUpdates { controller.checkForUpdates(nil) }
            return
        }
        #endif
        // Development builds have no release signing key. Never replace them automatically.
        NSWorkspace.shared.open(release.installerURL)
    }
}

struct SidebarUpdate: View {
    let updates: MacUpdates

    var body: some View {
        if let release = updates.checker.available {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Update available").font(.callout.weight(.medium))
                    Text("Tether \(release.version)").font(.caption).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                Button(updates.canInstall ? "Update" : "Download", action: updates.performUpdate)
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .accessibilityLabel("Update Tether to \(release.version)")
                    .help(updates.canInstall ? "Review the update and restart when ready" : "Download the Mac installer")
            }
            .padding(12)
            .background(.regularMaterial, in: .rect(cornerRadius: 14))
            .padding(10)
        }
    }
}

struct UpdatesPane: View {
    let updates: MacUpdates

    var body: some View {
        @Bindable var checker = updates.checker
        Form {
            Section {
                HStack(spacing: 12) {
                    Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 48, height: 48)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Tether for Mac").font(.headline)
                        Text("Version \(checker.installed)").foregroundStyle(.secondary)
                    }
                    Spacer()
                    if checker.checking { ProgressView().controlSize(.small) }
                    Button("Check Now") { checker.check(manual: true) }.disabled(checker.checking)
                }
                if let release = checker.available {
                    HStack {
                        VStack(alignment: .leading, spacing: 4) {
                            Label("Version \(release.version) available", systemImage: "arrow.down.circle.fill")
                                .font(.headline).foregroundStyle(.tint)
                            Link("What’s new", destination: release.notesURL)
                        }
                        Spacer()
                        Button(updates.canInstall ? "Update" : "Download Installer", action: updates.performUpdate)
                            .buttonStyle(.borderedProminent)
                    }
                    Text(updates.canInstall
                         ? "You’ll choose when to restart. Finish active jobs and screen sessions first."
                         : "Open the downloaded disk image, quit Tether and drag the new app to Applications.")
                        .font(.callout).foregroundStyle(.secondary)
                }
                if checker.checking {
                    Text("Checking for updates…").foregroundStyle(.secondary)
                } else if checker.failed {
                    Label("Couldn’t check for updates. Try again later.", systemImage: "exclamationmark.triangle")
                } else if checker.available == nil, checker.lastChecked != nil {
                    Label("Tether is up to date", systemImage: "checkmark.circle.fill")
                }
                if let date = checker.lastChecked {
                    Text("Last checked \(date.formatted(date: .abbreviated, time: .shortened))")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            Section {
                Toggle("Automatically check for updates", isOn: $checker.automatic)
            } footer: {
                Text("Tether checks GitHub for stable releases at launch and every six hours. Private Mode pauses these checks. Nothing installs without your approval.")
            }
        }.formStyle(.grouped)
    }
}
