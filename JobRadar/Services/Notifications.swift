import BackgroundTasks
import Foundation
import UIKit
import UserNotifications

/// Local notification scheduling. Note: reliable server-side monitoring (new
/// email, recruiter replies) is a backend + APNs concern; on-device scheduling
/// only covers deterministic local reminders (follow-ups, digests).
final class NotificationManager: NSObject, UNUserNotificationCenterDelegate {
    static let shared = NotificationManager()
    private let center = UNUserNotificationCenter.current()
    /// Opens the Orbit link a tapped notification carries.
    var openURLHandler: (@MainActor (URL) -> Void)?

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        if let route = response.notification.request.content.userInfo["orbitURL"] as? String,
           let url = URL(string: route) {
            Task { @MainActor in self.openURLHandler?(url) }
        }
        completionHandler()
    }

    /// Summaries still show while Orbit is open. Other alerts keep their
    /// earlier behavior and stay quiet in the foreground.
    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        if notification.request.content.categoryIdentifier == DailySummaryScheduler.categoryIdentifier {
            completionHandler([.banner, .list, .sound])
        } else {
            completionHandler([])
        }
    }

    func requestAuthorization() async {
        _ = try? await center.requestAuthorization(options: [.alert, .badge, .sound])
        await MainActor.run { UIApplication.shared.registerForRemoteNotifications() }
    }

    func scheduleReminder(for application: JobApplicationDTO) async {
        let identifier = "job-reminder-\(application.id)"
        center.removePendingNotificationRequests(withIdentifiers: [identifier])
        guard let dateText = application.followUpDate,
              let date = DateFormatters.api.date(from: dateText),
              !JobStatus(normalizing: application.status).isClosed else { return }

        var components = Calendar.current.dateComponents([.year, .month, .day], from: date)
        components.hour = 9
        let content = UNMutableNotificationContent()
        content.title = "Follow up with \(application.company)"
        content.body = application.nextAction.isEmpty ? "Check the latest status for \(application.role)." : application.nextAction
        content.sound = .default
        content.userInfo = ["applicationID": application.id]
        let request = UNNotificationRequest(
            identifier: identifier,
            content: content,
            trigger: UNCalendarNotificationTrigger(dateMatching: components, repeats: false)
        )
        try? await center.add(request)
    }

    func scheduleReminderNotification(id: UUID, title: String, body: String, date: Date) async {
        let identifier = "orbit-reminder-\(id.uuidString)"
        center.removePendingNotificationRequests(withIdentifiers: [identifier])
        guard date > .now else { return }
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        content.userInfo = ["reminderID": id.uuidString]
        let trigger = UNTimeIntervalNotificationTrigger(
            timeInterval: max(1, date.timeIntervalSinceNow), repeats: false
        )
        try? await center.add(UNNotificationRequest(identifier: identifier, content: content, trigger: trigger))
    }

    func scheduleTaskNotification(id: UUID, title: String, body: String, date: Date) async {
        let identifier = "orbit-task-\(id.uuidString)"
        center.removePendingNotificationRequests(withIdentifiers: [identifier])
        guard date > .now else { return }
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        content.userInfo = ["taskID": id.uuidString]
        let trigger = UNTimeIntervalNotificationTrigger(
            timeInterval: max(1, date.timeIntervalSinceNow), repeats: false
        )
        try? await center.add(UNNotificationRequest(identifier: identifier, content: content, trigger: trigger))
    }

    func cancelReminder(id: UUID) {
        center.removePendingNotificationRequests(withIdentifiers: ["orbit-reminder-\(id.uuidString)"])
    }

    func cancelJobReminder(applicationID: Int) {
        center.removePendingNotificationRequests(withIdentifiers: ["job-reminder-\(applicationID)"])
    }

    func cancelTaskAlert(id: UUID) {
        center.removePendingNotificationRequests(withIdentifiers: ["orbit-task-\(id.uuidString)"])
    }

    func rescheduleAll(_ applications: [JobApplicationDTO]) async {
        for application in applications { await scheduleReminder(for: application) }
    }
}

/// Registers and schedules background refresh. Real monitoring should live on
/// the backend; this only opportunistically refreshes cached data.
@MainActor
final class BackgroundRefreshManager {
    static let shared = BackgroundRefreshManager()
    static let identifier = "com.hetpatel.jobradar.refresh"
    var refreshHandler: (() async -> Bool)?

    func register() {
        BGTaskScheduler.shared.register(forTaskWithIdentifier: Self.identifier, using: nil) { task in
            guard let refreshTask = task as? BGAppRefreshTask else { return }
            Task { @MainActor in
                self.schedule()
                let success = await self.refreshHandler?() ?? false
                refreshTask.setTaskCompleted(success: success)
            }
        }
    }

    func schedule() {
        let request = BGAppRefreshTaskRequest(identifier: Self.identifier)
        // iOS still decides when it runs; this only says how soon it may.
        request.earliestBeginDate = DailySummaryCoordinator.shared.preferredRefreshDate()
        try? BGTaskScheduler.shared.submit(request)
    }
}
