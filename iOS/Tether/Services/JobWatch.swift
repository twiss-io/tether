import ActivityKit
import WidgetKit
import BackgroundTasks
import RemoteClient
import RemoteCore
import UIKit
import UserNotifications

/// Keeps the app listening while your Mac works and you've put the phone away, and tells you when a job finishes or needs you.
@MainActor
final class JobWatch: NSObject, UNUserNotificationCenterDelegate {
    private static let taskId = "io.tethermac.app.job"
    private unowned let model: AppModel
    private var background = UIBackgroundTaskIdentifier.invalid
    private var watching = false
    private let quiet = ProcessInfo.processInfo.arguments.contains("-resetState")     // interface tests: no permission questions

    init(model: AppModel) {
        self.model = model
        super.init()
        UNUserNotificationCenter.current().delegate = self
        BGTaskScheduler.shared.register(forTaskWithIdentifier: Self.taskId, using: .main) { [weak self] task in
            MainActor.assumeIsolated {
                guard let task = task as? BGContinuedProcessingTask, let self else { task.setTaskCompleted(success: false); return }
                self.follow(task)
            }
        }
    }

    private var running: [RequestCard] { model.store.cards.filter(\.isRunning) }

    /// Asked the first time you ask your Mac for something, when it's clear why.
    func askPermission() {
        guard !quiet else { return }
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    /// The app is leaving the screen.
    func leaving() {
        guard !running.isEmpty, !watching else { return }
        let request = BGContinuedProcessingTaskRequest(identifier: Self.taskId, title: "Your Mac is working", subtitle: "Open Tether for details")
        request.strategy = .fail
        try? BGTaskScheduler.shared.submit(request)
        // Some extra time at least, if iOS won't run it.
        if background == .invalid { background = UIApplication.shared.beginBackgroundTask { [weak self] in MainActor.assumeIsolated { self?.endBackground() } } }
    }

    func returned() { endBackground(); refreshActivity(); publishStatus(force: true) }

    private var published: WidgetSnapshot?
    private let writer = DispatchQueue(label: "io.tethermac.widget-status")
    func publishStatus(force: Bool = false) {
        guard !quiet else { return }
        let tasks = running
        let active = model.session.state == .connected
        let count = model.store.cards.lazy.filter { $0.status == .done && Calendar.current.isDateInToday($0.createdAt) }.count
        let value = model.session.mac == nil ? nil : WidgetSnapshot(checked: Date(), connected: active,
            waiting: tasks.contains { $0.question != nil }, running: tasks.count, completed: count)
        if !force, let old = published, let value, old.connected == value.connected,
           old.waiting == value.waiting, old.running == value.running, old.completed == value.completed,
           Date().timeIntervalSince(old.checked) < 300 { return }
        published = value
        writer.async {
            if WidgetSnapshot.save(value) { WidgetCenter.shared.reloadTimelines(ofKind: "TetherLaunch") }
        }
    }

    private var activity: Activity<JobActivity>?
    private var state: JobActivity.ContentState?
    private var dismissed = false
    private var publishing: Task<Void, Never>?

    func macChanged() {
        let old = activity
        activity = nil
        state = nil
        dismissed = false
        publishing?.cancel()
        Task { await old?.end(nil, dismissalPolicy: .immediate) }
    }

    /// A single aggregate Live Activity prioritises the job needing an answer.
    /// Publish only real state changes, never streaming text, filenames or an estimated percentage.
    func refreshActivity() {
        guard !quiet else { return }
        if activity == nil, state == nil, !dismissed {
            activity = Activity<JobActivity>.activities.first { $0.activityState == .active || $0.activityState == .stale }
        }
        if let activity, activity.activityState == .dismissed || activity.activityState == .ended {
            dismissed = true
            self.activity = nil
        }
        let jobs = running
        guard let card = jobs.first(where: { $0.question != nil }) ?? jobs.last else {
            dismissed = false
            guard let old = activity else { state = nil; return }
            let id = state?.request ?? old.content.state.request
            let final = model.store.cards.first { $0.id == id }
            let phase: JobActivity.ContentState.Phase = final?.status == .done ? .done : final?.status == .failed ? .failed : .stopped
            let finished = JobActivity.ContentState(phase: phase, steps: final?.steps.count ?? 0, count: 0, request: id)
            activity = nil
            state = nil
            publishing?.cancel()
            Task { await old.end(ActivityContent(state: finished, staleDate: nil), dismissalPolicy: .after(Date().addingTimeInterval(12))) }
            return
        }
        let next = JobActivity.ContentState(phase: card.question == nil ? .running : .waiting,
                                            steps: card.steps.count, count: jobs.count, request: card.id)
        guard !dismissed, next != state || activity?.activityState == .stale else { return }
        let content = ActivityContent(state: next, staleDate: Date().addingTimeInterval(180))
        if let activity {
            state = next
            publishing?.cancel()
            publishing = Task {
                guard !Task.isCancelled else { return }
                await activity.update(content)
            }
        } else if UIApplication.shared.applicationState == .active, ActivityAuthorizationInfo().areActivitiesEnabled {
            activity = try? Activity.request(attributes: JobActivity(started: card.createdAt), content: content)
            if activity != nil { state = next }
        }
    }

    private func endBackground() {
        guard background != .invalid else { return }
        UIApplication.shared.endBackgroundTask(background)
        background = .invalid
    }

    private func follow(_ task: BGContinuedProcessingTask) {
        watching = true
        var expired = false
        task.expirationHandler = { MainActor.assumeIsolated { expired = true } }
        task.progress.totalUnitCount = 1000
        Task {
            while !running.isEmpty, !expired {
                // Nobody knows how long is left, so it creeps forward; iOS stops a task that looks stuck.
                let left = task.progress.totalUnitCount - task.progress.completedUnitCount
                task.progress.completedUnitCount += max(1, left / 120)
                let jobs = running
                task.updateTitle(jobs.count == 1 ? "Your Mac is working" : "\(jobs.count) jobs running", subtitle: jobs.contains { $0.question != nil } ? "Needs your answer" : "Open Tether for details")
                try? await Task.sleep(for: .seconds(1))
            }
            task.progress.completedUnitCount = task.progress.totalUnitCount
            task.setTaskCompleted(success: !expired)
            watching = false
        }
    }

    /// Something arrived from the Mac.
    func heard(_ m: ServerMessage) {
        if case .jobAlertsReady(let ready) = m { JobPush.shared.acknowledged(ready); return }
        refreshActivity()
        guard JobPush.shared.useLocalAlerts, UIApplication.shared.applicationState != .active, let id = m.requestId, let card = model.store.cards.first(where: { $0.id == id }) else { return }
        switch m {
        case .answer(_, _, let text, let status) where status != .cancelled: notify(id, title: status == .done ? "Done: \(card.text)" : "Didn't work: \(card.text)", body: text)
        case .question(_, _, _, _, let text, _, _): notify(id, title: "Your Mac needs you", body: text)
        default: break
        }
    }

    private func notify(_ id: UUID, title: String, body: String) {
        let c = UNMutableNotificationContent()
        c.title = title.hasPrefix("Done:") ? "Tether finished a task" : title.hasPrefix("Didn’t work") || title.hasPrefix("Didn't work") ? "Tether needs attention" : "Your Mac needs you"
        c.body = "Open Tether to review this request."
        c.threadIdentifier = "tether-jobs"
        c.userInfo = ["request": id.uuidString]
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: id.uuidString, content: c, trigger: nil))
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        let id = (response.notification.request.content.userInfo["request"] as? String).flatMap(UUID.init)
        guard let id else { return }
        await MainActor.run { SurfaceLaunch.shared.open(.jobs, request: id) }
    }
}
