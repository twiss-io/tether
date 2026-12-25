import SwiftUI
import UIKit
import UserNotifications
import RemoteCore
import RemoteClient

@MainActor
final class PushDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
        JobPush.shared.registered(deviceToken)
    }

    func application(_ application: UIApplication, didFailToRegisterForRemoteNotificationsWithError error: Error) {
        JobPush.shared.registrationFailed()
    }
}

/// Each paired Mac requires its own opt-in. Registration tokens stay in memory.
@MainActor @Observable
final class JobPush {
    static let shared = JobPush()
    private var token: String?
    private var readyFor: Data?
    private(set) var status = ""
    private var preference: String? {
        AppModel.shared.mac.map { "pushFor." + $0.id.base64EncodedString() }
    }
    private var environment: String { Bundle.main.object(forInfoDictionaryKey: "TetherPushEnvironment") as? String ?? "" }
    var available: Bool { ["development", "production"].contains(environment) }

    var enabled: Bool {
        guard let preference else { return false }
        return UserDefaults.standard.bool(forKey: preference)
    }

    func setEnabled(_ enabled: Bool) {
        guard let preference else { return }
        UserDefaults.standard.set(enabled, forKey: preference)
        refresh()
    }

    func refresh() {
        readyFor = nil
        guard available, enabled else {
            status = "Local alerts only"
            publish(nil)
            return
        }
        guard let target = AppModel.shared.mac?.id else { return }
        status = "Checking notification access…"
        Task {
            let granted = (try? await UNUserNotificationCenter.current().requestAuthorization(options: [.sound, .alert])) == true
            guard enabled, AppModel.shared.mac?.id == target else { return }
            guard granted else {
                status = "Allow notifications in iPhone Settings."
                publish(nil)
                return
            }
            UIApplication.shared.registerForRemoteNotifications()
            if let token { publish(token) }
        }
    }

    func registered(_ data: Data) {
        token = data.map { String(format: "%02x", $0) }.joined()
        if enabled { publish(token) }
    }

    func registrationFailed() {
        readyFor = nil
        token = nil
        status = "Apple registration failed. Using local alerts."
        publish(nil)
    }

    private func publish(_ value: String?) {
        let model = AppModel.shared
        guard let target = model.mac?.id else { return }
        guard model.session.state == .connected else {
            if enabled { status = "Waiting for your Mac" }
            return
        }
        if value != nil { status = "Waiting for push support on your Mac" }
        Task {
            guard target == model.mac?.id, value == nil || enabled else { return }
            await model.session.send(.jobAlerts(token: value, sandbox: environment == "development"))
        }
    }

    func acknowledged(_ ready: Bool) {
        guard enabled, token != nil else { return }
        readyFor = ready ? AppModel.shared.mac?.id : nil
        status = ready ? "Registered with your Mac" : "Mac push unavailable. Using local alerts."
    }

    var useLocalAlerts: Bool { readyFor == nil || readyFor != AppModel.shared.mac?.id }
}

struct JobAlertSettings: View {
    @Environment(\.scenePhase) private var phase
    @Environment(\.openURL) private var openURL
    @State private var permission: UNAuthorizationStatus?
    @State private var enabled = JobPush.shared.enabled
    private let push = JobPush.shared

    var body: some View {
        Form {
            Section {
                Button("Open notification settings") {
                    if let url = URL(string: UIApplication.openNotificationSettingsURLString) { openURL(url) }
                }
                if permission == .notDetermined {
                    Button("Allow task notifications") {
                        Task {
                            _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])
                            await check()
                        }
                    }
                }
            } header: { Text("Task notifications") } footer: {
                Text(permission == .denied ? "Notifications are disabled in iOS." : "Local alerts work while Tether is running and connected. Alerts hide task text and results.")
            }
            Section {
                Toggle("Push from this Mac", isOn: $enabled)
                    .disabled(!push.available)
                    .onChange(of: enabled) { push.setEnabled(enabled) }
                if enabled { Text(push.status).font(.callout).foregroundStyle(.secondary) }
            } footer: {
                Text(push.available ? "Share this iPhone’s push token with the selected Mac to receive task results and approval alerts through Apple, even when Tether is suspended. Changes take effect when connected." : "Remote alerts require a push-enabled iPhone build and a configured Mac. This build uses local alerts.")
            }
        }
        .navigationTitle("Notifications")
        .task(id: phase) { if phase == .active { await check() } }
    }

    private func check() async { permission = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus }
}
