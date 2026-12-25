import Foundation
import IOKit.ps
import ServiceManagement
import SwiftUI

/// Never prevent manual sleep or keep a laptop awake on battery power.
@MainActor
final class PowerPolicy {
    private var assertion: NSObjectProtocol?
    func refresh() {
        guard UserDefaults.standard.bool(forKey: "keepOnPower"),
              let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let source = IOPSGetProvidingPowerSourceType(info)?.takeUnretainedValue(),
              source as String == kIOPSACPowerValue else { release(); return }
        if assertion == nil {
            assertion = ProcessInfo.processInfo.beginActivity(options: [.idleSystemSleepDisabled], reason: "Receive Tether requests on external power")
        }
    }
    func release() {
        if let assertion { ProcessInfo.processInfo.endActivity(assertion) }
        assertion = nil
    }
}

struct AvailabilitySettings: View {
    let runtime: HelperRuntime
    @AppStorage("keepOnPower") private var keep = false
    @State private var login = SMAppService.mainApp.status == .enabled
    @State private var problem: String?

    var body: some View {
        Section("Availability") {
            Toggle("Keep Mac awake on external power", isOn: $keep)
                .onChange(of: keep) { runtime.updatePower() }
            Text("Allows the display to sleep. Closing the lid or choosing Sleep may still disconnect Tether.")
                .font(.callout).foregroundStyle(.secondary)
            Toggle("Open Tether at login", isOn: Binding(get: { login }, set: { enabled in
                do {
                    if enabled { try SMAppService.mainApp.register() }
                    else { try SMAppService.mainApp.unregister() }
                    problem = SMAppService.mainApp.status == .requiresApproval ? "Allow Tether in System Settings → Login Items." : nil
                } catch { problem = error.localizedDescription }
                login = SMAppService.mainApp.status == .enabled
            }))
            if let problem { Text(problem).foregroundStyle(.secondary) }
        }
    }
}
