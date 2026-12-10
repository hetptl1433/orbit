import AppIntents
import Foundation
import WidgetKit

enum TaskPriority: String, Codable, CaseIterable, Identifiable, Sendable {
    case low, normal, high

    var id: String { rawValue }
    var label: String { rawValue.capitalized }
}

enum TaskSource: String, Codable, CaseIterable, Identifiable, Sendable {
    case manual, email, job, calendar, ai, automation

    var id: String { rawValue }
    var label: String { self == .ai ? "AI" : rawValue.capitalized }
}

enum TaskAlertStyle: String, Codable, CaseIterable, Identifiable, Sendable {
    case alarm, notification, none

    var id: String { rawValue }
    var label: String {
        switch self {
        case .alarm: "Alarm"
        case .notification: "Notification"
        case .none: "No alert"
        }
    }
}

/// Orbit's single To Do model. Items without a date stay local; adding a date
/// and time makes the same item eligible for alerts and Apple Calendar sync.
struct TaskItem: Codable, Identifiable, Hashable, Sendable {
    var id: UUID
    var title: String
    var notes: String
    var dueDate: Date?
    var priority: TaskPriority
    var isCompleted: Bool
    var createdAt: Date
    var updatedAt: Date
    var source: TaskSource
    var relatedEmailID: String?
    var relatedJobApplicationID: Int?
    var relatedCalendarEventID: String?
    /// The Apple Calendar event created for this task. This is intentionally
    /// separate from `relatedCalendarEventID`, which tracks an event that the
    /// user manually converted into a To Do.
    var appleCalendarEventID: String?
    /// Optional for backward-compatible decoding. A timed item with no stored
    /// choice uses `.alarm`, which is the product default.
    var alertStyle: TaskAlertStyle?

    init(
        id: UUID = UUID(),
        title: String,
        notes: String = "",
        dueDate: Date? = nil,
        priority: TaskPriority = .normal,
        isCompleted: Bool = false,
        createdAt: Date = .now,
        updatedAt: Date = .now,
        source: TaskSource = .manual,
        relatedEmailID: String? = nil,
        relatedJobApplicationID: Int? = nil,
        relatedCalendarEventID: String? = nil,
        appleCalendarEventID: String? = nil,
        alertStyle: TaskAlertStyle? = nil
    ) {
        self.id = id
        self.title = title
        self.notes = notes
        self.dueDate = dueDate
        self.priority = priority
        self.isCompleted = isCompleted
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.source = source
        self.relatedEmailID = relatedEmailID
        self.relatedJobApplicationID = relatedJobApplicationID
        self.relatedCalendarEventID = relatedCalendarEventID
        self.appleCalendarEventID = appleCalendarEventID
        self.alertStyle = alertStyle
    }

    var isOverdue: Bool { isOverdue(at: .now) }

    var isDueToday: Bool { isDueToday(at: .now) }

    /// Overdue as seen at `date`. Widgets prepare entries for later moments,
    /// such as midnight, so they cannot read the current clock.
    func isOverdue(at date: Date, calendar: Calendar = .current) -> Bool {
        guard !isCompleted, let dueDate else { return false }
        return dueDate < calendar.startOfDay(for: date)
    }

    func isDueToday(at date: Date, calendar: Calendar = .current) -> Bool {
        guard let dueDate else { return false }
        return calendar.isDate(dueDate, inSameDayAs: date)
    }

    var effectiveAlertStyle: TaskAlertStyle { alertStyle ?? .alarm }
}

/// Legacy storage model retained only so existing Reminder data can be migrated
/// into `TaskItem` after the unified To Do experience ships.
struct ReminderItem: Codable, Identifiable, Hashable, Sendable {
    var id: UUID
    var title: String
    var notes: String
    var fireDate: Date
    var isCompleted: Bool
    var createdAt: Date
    var updatedAt: Date
    var relatedTaskID: UUID?
    var relatedCalendarEventID: String?
    var alertStyle: TaskAlertStyle?

    init(
        id: UUID = UUID(),
        title: String,
        notes: String = "",
        fireDate: Date = .now,
        isCompleted: Bool = false,
        createdAt: Date = .now,
        updatedAt: Date = .now,
        relatedTaskID: UUID? = nil,
        relatedCalendarEventID: String? = nil,
        alertStyle: TaskAlertStyle? = nil
    ) {
        self.id = id
        self.title = title
        self.notes = notes
        self.fireDate = fireDate
        self.isCompleted = isCompleted
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.relatedTaskID = relatedTaskID
        self.relatedCalendarEventID = relatedCalendarEventID
        self.alertStyle = alertStyle
    }


    var effectiveAlertStyle: TaskAlertStyle { alertStyle ?? .alarm }
}

enum SharedTaskStore {
    static let appGroupID = "group.com.hetpatel.jobradar"
    static let storageKey = "orbit.tasks.v1"
    private static let reminderMigrationKey = "orbit.tasks.reminderMigration.v1"

    static func load() -> [TaskItem] {
        load(from: defaults)
    }

    static func load(from defaults: UserDefaults) -> [TaskItem] {
        loadIfReadable(from: defaults) ?? []
    }

    /// The stored list, or nil when something is stored but cannot be read.
    /// A writer must not treat unreadable data as an empty list, or its next
    /// save would erase every To Do.
    static func loadIfReadable() -> [TaskItem]? {
        loadIfReadable(from: defaults)
    }

    static func loadIfReadable(from defaults: UserDefaults) -> [TaskItem]? {
        guard let data = defaults.data(forKey: storageKey) else { return [] }
        return try? JSONDecoder().decode([TaskItem].self, from: data)
    }

    @discardableResult
    static func save(_ tasks: [TaskItem]) -> Bool {
        save(tasks, to: defaults)
    }

    @discardableResult
    static func save(_ tasks: [TaskItem], to defaults: UserDefaults) -> Bool {
        guard let data = try? JSONEncoder().encode(tasks) else { return false }
        defaults.set(data, forKey: storageKey)
        // UserDefaults synchronizes changes automatically. `synchronize()` is
        // obsolete and can return false even though the value was accepted,
        // which made callers roll their in-memory task change back and skip the
        // widget timeline reload.
        return true
    }

    @discardableResult
    static func complete(id: UUID) -> Bool {
        setCompletion(id: id, isCompleted: true)
    }

    /// Writes an explicit completion state so repeated widget/intent delivery
    /// cannot accidentally toggle a completed item back open.
    @discardableResult
    static func setCompletion(id: UUID, isCompleted: Bool) -> Bool {
        setCompletion(id: id, isCompleted: isCompleted, defaults: defaults)
    }

    @discardableResult
    static func setCompletion(
        id: UUID,
        isCompleted: Bool,
        defaults: UserDefaults
    ) -> Bool {
        var tasks = load(from: defaults)
        guard let index = tasks.firstIndex(where: { $0.id == id }) else { return false }
        guard tasks[index].isCompleted != isCompleted else { return true }
        tasks[index].isCompleted = isCompleted
        tasks[index].updatedAt = .now
        return save(tasks, to: defaults)
    }

    static func prioritized(
        _ tasks: [TaskItem],
        includingCompleted: Bool = false,
        at date: Date = .now
    ) -> [TaskItem] {
        tasks
            .filter { includingCompleted || !$0.isCompleted }
            .sorted { lhs, rhs in
                let a = rank(lhs, at: date)
                let b = rank(rhs, at: date)
                if a != b { return a < b }
                if lhs.dueDate != rhs.dueDate {
                    return (lhs.dueDate ?? .distantFuture) < (rhs.dueDate ?? .distantFuture)
                }
                return lhs.updatedAt > rhs.updatedAt
            }
    }

    /// One-time, lossless migration from the former separate Reminder list.
    /// IDs and linked Apple Calendar identifiers are retained so old deep links,
    /// alerts, and calendar events continue to resolve to the unified To Do.
    @discardableResult
    static func migrateLegacyRemindersIfNeeded() -> [TaskItem] {
        guard !defaults.bool(forKey: reminderMigrationKey) else { return [] }
        let reminders = SharedReminderStore.load()
        let existing = load()
        let merged = merging(existing, with: reminders)
        let migratedIDs = Set(merged.map(\.id)).subtracting(Set(existing.map(\.id)))
        let migrated = merged.filter { migratedIDs.contains($0.id) }

        guard save(merged) else { return [] }
        _ = SharedReminderStore.save([])
        defaults.set(true, forKey: reminderMigrationKey)
        return migrated
    }

    /// Pure merge used by the migration and unit tests. Existing To Dos win an
    /// unlikely UUID collision so migration can never overwrite current data.
    static func merging(_ tasks: [TaskItem], with reminders: [ReminderItem]) -> [TaskItem] {
        var result = tasks
        var existingIDs = Set(tasks.map(\.id))
        for reminder in reminders where !existingIDs.contains(reminder.id) {
            result.append(TaskItem(
                id: reminder.id,
                title: reminder.title,
                notes: reminder.notes,
                dueDate: reminder.fireDate,
                priority: .normal,
                isCompleted: reminder.isCompleted,
                createdAt: reminder.createdAt,
                updatedAt: reminder.updatedAt,
                source: .manual,
                appleCalendarEventID: reminder.relatedCalendarEventID,
                alertStyle: reminder.alertStyle
            ))
            existingIDs.insert(reminder.id)
        }
        return result
    }

    private static var defaults: UserDefaults {
        UserDefaults(suiteName: appGroupID) ?? .standard
    }

    private static func rank(_ task: TaskItem, at date: Date) -> Int {
        if task.isOverdue(at: date) { return 0 }
        if task.isDueToday(at: date) { return 1 }
        if task.priority == .high { return 2 }
        if task.source == .ai || task.source == .email { return 3 }
        return 4
    }
}

/// Keeps the To Do widgets in step with the task store.
enum TaskWidgetRefresh {
    /// The Alerts widget reads the task store too, for overdue and due-soon To Dos.
    static let kinds = ["OrbitTasksWidget", "OrbitRemindersWidget", ImportantAlertsStore.widgetKind]

    /// The widgets ask for a fresh timeline this often even when nothing
    /// changed. Every write already reloads them, so this only catches a reload
    /// the system dropped. WidgetKit gives each widget roughly 40 to 70 reloads
    /// a day; polling every 15 or 20 minutes used all of it, so reloads after a
    /// task was added from Siri, the Watch or the background were held back.
    static let fallbackInterval: TimeInterval = 60 * 60

    /// Call after every write to the task store.
    static func reload() {
        for kind in kinds {
            WidgetCenter.shared.reloadTimelines(ofKind: kind)
        }
    }

    /// The moments a timeline needs an entry for: now, then each coming local
    /// midnight, when today's items become overdue and tomorrow's become
    /// today's. Those changes happen with no write, so no reload marks them.
    static func entryDates(
        from now: Date,
        midnights: Int = 2,
        calendar: Calendar = .current
    ) -> [Date] {
        var dates = [now]
        var day = calendar.startOfDay(for: now)
        for _ in 0..<midnights {
            guard let next = calendar.date(byAdding: .day, value: 1, to: day) else { break }
            // Where a clock change skips midnight, the day starts at 1 AM.
            day = calendar.startOfDay(for: next)
            dates.append(day)
        }
        return dates
    }

    static func nextReload(after now: Date) -> Date {
        now.addingTimeInterval(fallbackInterval)
    }
}

/// Tells a running Orbit app that another process (a widget button, Siri or
/// Shortcuts) changed the task store, so its list does not stay stale and a
/// later save cannot write over the change.
enum TaskStoreChangeSignal {
    /// Prefixed with the App Group so it can cross extension sandboxes.
    static let name = "\(SharedTaskStore.appGroupID).tasks-changed"

    static func post() {
        CFNotificationCenterPostNotification(
            CFNotificationCenterGetDarwinNotifyCenter(),
            CFNotificationName(name as CFString),
            nil,
            nil,
            true
        )
    }
}

enum SharedReminderStore {
    static let storageKey = "orbit.reminders.v1"

    static func load() -> [ReminderItem] {
        load(from: defaults)
    }

    static func load(from defaults: UserDefaults) -> [ReminderItem] {
        guard let data = defaults.data(forKey: storageKey),
              let values = try? JSONDecoder().decode([ReminderItem].self, from: data) else { return [] }
        return values
    }

    @discardableResult
    static func save(_ reminders: [ReminderItem]) -> Bool {
        save(reminders, to: defaults)
    }

    @discardableResult
    static func save(_ reminders: [ReminderItem], to defaults: UserDefaults) -> Bool {
        guard let data = try? JSONEncoder().encode(reminders) else { return false }
        defaults.set(data, forKey: storageKey)
        return true
    }

    @discardableResult
    static func complete(id: UUID) -> Bool {
        setCompletion(id: id, isCompleted: true)
    }

    @discardableResult
    static func setCompletion(id: UUID, isCompleted: Bool) -> Bool {
        setCompletion(id: id, isCompleted: isCompleted, defaults: defaults)
    }

    @discardableResult
    static func setCompletion(
        id: UUID,
        isCompleted: Bool,
        defaults: UserDefaults
    ) -> Bool {
        var reminders = load(from: defaults)
        guard let index = reminders.firstIndex(where: { $0.id == id }) else { return false }
        guard reminders[index].isCompleted != isCompleted else { return true }
        reminders[index].isCompleted = isCompleted
        reminders[index].updatedAt = .now
        return save(reminders, to: defaults)
    }

    private static var defaults: UserDefaults {
        UserDefaults(suiteName: SharedTaskStore.appGroupID) ?? .standard
    }
}

enum OrbitIntegrationPreferences {
    static let appleCalendarSyncKey = "orbit.appleCalendarSyncEnabled"

    static var appleCalendarSyncEnabled: Bool {
        get { UserDefaults.standard.bool(forKey: appleCalendarSyncKey) }
        set { UserDefaults.standard.set(newValue, forKey: appleCalendarSyncKey) }
    }
}

/// Destinations that can be opened by system surfaces such as Control Center.
/// Keeping this in the shared app/widget target lets the control persist its
/// request before iOS brings the main app to the foreground.
enum OrbitLaunchTarget: String, AppEnum {
    case voice
    case quickTaskCapture

    static var typeDisplayRepresentation = TypeDisplayRepresentation(name: "Orbit Destination")
    static var caseDisplayRepresentations: [Self: DisplayRepresentation] = [
        .voice: "Live Voice",
        .quickTaskCapture: "Quick To Do"
    ]
}

enum OrbitPendingLaunchStore {
    private static let pendingLaunchKey = "orbit.pendingLaunch.v1"

    static func request(
        _ target: OrbitLaunchTarget,
        defaults: UserDefaults = appGroupDefaults
    ) {
        defaults.set(target.rawValue, forKey: pendingLaunchKey)
    }

    /// Reads and clears in one operation from the caller's perspective so a
    /// foreground notification cannot present the same destination twice.
    static func consume(
        defaults: UserDefaults = appGroupDefaults
    ) -> OrbitLaunchTarget? {
        guard let rawValue = defaults.string(forKey: pendingLaunchKey),
              let target = OrbitLaunchTarget(rawValue: rawValue) else { return nil }
        defaults.removeObject(forKey: pendingLaunchKey)
        return target
    }

    private static var appGroupDefaults: UserDefaults {
        UserDefaults(suiteName: SharedTaskStore.appGroupID) ?? .standard
    }
}

/// Opens Orbit and leaves a durable launch request for the app to consume.
/// A custom OpenIntent is required because OpenURLIntent supports universal
/// links, not Orbit's custom URL scheme.
struct OpenOrbitIntent: OpenIntent {
    static var title: LocalizedStringResource = "Open Orbit"
    static var description = IntentDescription("Opens Orbit directly at the requested destination.")

    @Parameter(title: "Destination") var target: OrbitLaunchTarget

    init() {
        target = .voice
    }

    init(target: OrbitLaunchTarget) {
        self.target = target
    }

    func perform() async throws -> some IntentResult {
        OrbitPendingLaunchStore.request(target)
        return .result()
    }
}
