import Combine
import Foundation
import UIKit

@MainActor
final class TaskRepository: ObservableObject {
    @Published private(set) var tasks: [TaskItem] = []
    @Published private(set) var suggestions: [TaskItem] = []
    @Published private(set) var calendarSyncEnabled = false
    @Published private(set) var calendarSyncError: String?
    @Published var openTaskID: UUID?
    @Published var createTaskRequested = false

    private let appleCalendar = AppleCalendarService()
    private let watchSync: WatchTaskSyncService
    private var observers: Set<AnyCancellable> = []

    var prioritizedOpen: [TaskItem] { SharedTaskStore.prioritized(tasks) }
    var today: [TaskItem] {
        prioritizedOpen.filter { $0.isOverdue || $0.isDueToday || $0.dueDate == nil }
    }
    var completed: [TaskItem] { tasks.filter(\.isCompleted).sorted { $0.updatedAt > $1.updatedAt } }

    init(watchSync: WatchTaskSyncService = .shared) {
        self.watchSync = watchSync
        let migrated = SharedTaskStore.migrateLegacyRemindersIfNeeded()
        watchSync.onTaskCompleted = { [weak self] id in
            self?.completeFromWatch(id)
        }
        watchSync.start()
        reload()
        observeOutsideChanges()
        calendarSyncEnabled = OrbitIntegrationPreferences.appleCalendarSyncEnabled
        let migratedIDs = Set(migrated.map(\.id))
        let storedTasks = tasks.filter { !migratedIDs.contains($0.id) }
        Task {
            for task in migrated {
                // Cancel the legacy notification namespace before scheduling
                // the same item through the unified To Do path.
                await TaskAlertScheduler.shared.cancel(reminderID: task.id)
                await TaskAlertScheduler.shared.synchronize(task: task)
            }
            await TaskAlertScheduler.shared.refreshPendingAlarmPresentationsIfNeeded(tasks: storedTasks)
        }
        for task in migrated {
            if calendarSyncEnabled { synchronizeToApple(task.id) }
        }
    }

    func reload() {
        tasks = SharedTaskStore.load()
        watchSync.publish(tasks: tasks)
    }

    /// Widget buttons, Siri and Shortcuts write the same store outside this
    /// object. Start every change from the stored list, so a change made there
    /// since the last reload (such as a To Do ticked off on the widget just
    /// before Quick Add opened) is kept rather than written over.
    private func adoptStoredTasks() {
        guard let stored = SharedTaskStore.loadIfReadable(), stored != tasks else { return }
        tasks = stored
    }

    private func observeOutsideChanges() {
        TaskStoreChangeObserver.shared.start()
        NotificationCenter.default.publisher(for: TaskStoreChangeObserver.didChange)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                guard let self else { return }
                let previous = tasks
                adoptStoredTasks()
                if tasks != previous { watchSync.publish(tasks: tasks) }
            }
            .store(in: &observers)
        // Midnight, a time zone change or a clock change moves items between
        // Today and Overdue with no write. Redraw the lists and the widgets.
        NotificationCenter.default.publisher(for: UIApplication.significantTimeChangeNotification)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.objectWillChange.send()
                TaskWidgetRefresh.reload()
            }
            .store(in: &observers)
    }

    @discardableResult
    func add(_ item: TaskItem) -> Bool {
        adoptStoredTasks()
        var value = item
        value.title = value.title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.title.isEmpty else { return false }
        value.updatedAt = .now
        let previous = tasks
        tasks.append(value)
        guard persistAndSynchronize(value.id) else {
            tasks = previous
            return false
        }
        return true
    }

    @discardableResult
    func update(_ item: TaskItem) -> Bool {
        adoptStoredTasks()
        guard let index = tasks.firstIndex(where: { $0.id == item.id }) else { return false }
        let previous = tasks[index]
        var value = item
        value.updatedAt = .now
        tasks[index] = value
        guard persistAndSynchronize(value.id) else {
            tasks[index] = previous
            return false
        }
        return true
    }

    @discardableResult
    func toggle(_ item: TaskItem) -> Bool {
        adoptStoredTasks()
        guard let current = tasks.first(where: { $0.id == item.id }) else { return false }
        return setCompletion(item.id, isCompleted: !current.isCompleted)
    }

    /// Sets completion to an explicit value so UI undo and external sync are
    /// idempotent even if the task changed during the undo window.
    @discardableResult
    func setCompletion(_ id: UUID, isCompleted: Bool) -> Bool {
        adoptStoredTasks()
        guard let index = tasks.firstIndex(where: { $0.id == id }) else { return false }
        guard tasks[index].isCompleted != isCompleted else { return true }
        let previous = tasks
        var updated = tasks
        updated[index].isCompleted = isCompleted
        updated[index].updatedAt = .now
        // Assign a fresh collection so every completion produces one reliable
        // @Published change for Home and To Do, without requiring a reload.
        tasks = updated
        guard persistAndSynchronize(id) else {
            tasks = previous
            return false
        }
        return true
    }

    private func completeFromWatch(_ id: UUID) {
        _ = setCompletion(id, isCompleted: true)
    }

    @discardableResult
    func delete(_ item: TaskItem) -> Bool {
        adoptStoredTasks()
        guard let index = tasks.firstIndex(where: { $0.id == item.id }) else { return false }
        let previous = tasks
        tasks.remove(at: index)
        guard persist() else {
            tasks = previous
            return false
        }
        Task { await TaskAlertScheduler.shared.cancel(taskID: item.id) }
        if calendarSyncEnabled {
            do { try appleCalendar.deleteTaskEvent(identifier: item.appleCalendarEventID) }
            catch { calendarSyncError = error.localizedDescription }
        }
        return true
    }

    @discardableResult
    func reschedule(_ item: TaskItem, to date: Date?) -> Bool {
        adoptStoredTasks()
        guard var value = tasks.first(where: { $0.id == item.id }) else { return false }
        value.dueDate = date
        return update(value)
    }

    func propose(
        from messages: [InboxMessage],
        updates: [DetectedJobUpdate],
        excludingResolvedEmailIDs: Set<String> = []
    ) {
        let existingLinks = Set(tasks.compactMap(\.relatedEmailID))
            .union(excludingResolvedEmailIDs)
        var proposed = messages.filter { $0.actionRequired && !existingLinks.contains($0.id) }.map { message in
            TaskItem(
                title: "Respond: \(message.sender)",
                notes: message.aiSummary,
                dueDate: Calendar.current.date(bySettingHour: 17, minute: 0, second: 0, of: .now),
                priority: message.importance == .high ? .high : .normal,
                source: .email,
                relatedEmailID: message.id
            )
        }
        proposed += updates.filter { !$0.nextAction.isEmpty && !existingLinks.contains($0.sourceMessageID ?? "") }.map { update in
            TaskItem(
                title: update.nextAction,
                notes: "\(update.company) · \(update.reason)",
                dueDate: Calendar.current.date(byAdding: .day, value: 1, to: .now),
                priority: .high,
                source: .ai,
                relatedEmailID: update.sourceMessageID
            )
        }
        suggestions = Dictionary(grouping: proposed, by: { $0.relatedEmailID ?? $0.title.lowercased() })
            .compactMap(\.value.first)
    }

    @discardableResult
    func acceptSuggestion(_ item: TaskItem) -> Bool {
        guard add(item) else { return false }
        suggestions.removeAll { $0.id == item.id }
        return true
    }

    func dismissSuggestion(_ item: TaskItem) { suggestions.removeAll { $0.id == item.id } }

    func setAppleCalendarSyncEnabled(_ enabled: Bool) {
        calendarSyncEnabled = enabled
        OrbitIntegrationPreferences.appleCalendarSyncEnabled = enabled
        calendarSyncError = nil
        if enabled { reconcileWithAppleCalendar() }
    }

    func reconcileWithAppleCalendar() {
        guard calendarSyncEnabled else { return }
        adoptStoredTasks()
        do {
            // This runs on every calendar refresh, and usually nothing was
            // edited in Calendar. Only save, reload widgets, and reschedule
            // alerts for To Dos that Calendar actually changed.
            let merged = try appleCalendar.mergeLinkedTaskChanges(into: tasks)
            let previous = Dictionary(tasks.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            let changed = merged.filter { previous[$0.id] != $0 }
            if !changed.isEmpty {
                tasks = merged
                persist()
            }
            for task in tasks where !task.isCompleted {
                synchronizeToApple(task.id)
            }
            for task in changed {
                Task { await TaskAlertScheduler.shared.synchronize(task: task) }
            }
            calendarSyncError = nil
        } catch {
            calendarSyncError = error.localizedDescription
        }
    }

    /// Only tasks the user explicitly created from a calendar event are linked.
    /// Subsequent provider changes update that task; unrelated events are ignored.
    func mergeLinkedCalendarEvents(_ events: [UnifiedCalendarEvent]) {
        adoptStoredTasks()
        let byID = Dictionary(events.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var changedIDs: [UUID] = []
        for index in tasks.indices {
            guard tasks[index].source == .calendar,
                  let eventID = tasks[index].relatedCalendarEventID,
                  let event = byID[eventID] else { continue }
            if tasks[index].title != event.title || tasks[index].dueDate != event.start {
                tasks[index].title = event.title
                tasks[index].dueDate = event.start
                tasks[index].updatedAt = .now
                changedIDs.append(tasks[index].id)
            }
        }
        if !changedIDs.isEmpty {
            persist()
            for id in changedIDs {
                guard let task = tasks.first(where: { $0.id == id }) else { continue }
                Task { await TaskAlertScheduler.shared.synchronize(task: task) }
            }
        }
    }

    @discardableResult
    private func persistAndSynchronize(_ id: UUID) -> Bool {
        guard persist() else { return false }
        guard let task = tasks.first(where: { $0.id == id }) else { return true }
        Task { await TaskAlertScheduler.shared.synchronize(task: task) }
        // A title-only Quick Add has nothing to mirror. Avoid touching EventKit
        // on the latency-sensitive save path unless an event must be created or
        // an existing linked event must be removed.
        if calendarSyncEnabled,
           task.dueDate != nil || task.appleCalendarEventID != nil {
            synchronizeToApple(id)
        }
        return true
    }

    private func synchronizeToApple(_ id: UUID) {
        guard let index = tasks.firstIndex(where: { $0.id == id }) else { return }
        do {
            let identifier = try appleCalendar.synchronize(tasks[index])
            if tasks[index].appleCalendarEventID != identifier {
                tasks[index].appleCalendarEventID = identifier
                tasks[index].updatedAt = .now
                persist()
            }
            calendarSyncError = nil
        } catch {
            calendarSyncError = error.localizedDescription
        }
    }

    @discardableResult
    private func persist() -> Bool {
        guard SharedTaskStore.save(tasks) else { return false }
        watchSync.publish(tasks: tasks)
        TaskWidgetRefresh.reload()
        return true
    }
}

/// Turns the cross-process `TaskStoreChangeSignal` into a main-thread
/// `NotificationCenter` post, so observers never handle a raw C callback.
final class TaskStoreChangeObserver {
    static let shared = TaskStoreChangeObserver()
    static let didChange = Notification.Name("orbit.taskStoreChangedElsewhere")

    private var isStarted = false

    private init() {}

    func start() {
        guard !isStarted else { return }
        isStarted = true
        // `shared` lives for the whole process, so the unretained pointer is safe.
        CFNotificationCenterAddObserver(
            CFNotificationCenterGetDarwinNotifyCenter(),
            Unmanaged.passUnretained(self).toOpaque(),
            { _, _, _, _, _ in
                DispatchQueue.main.async {
                    NotificationCenter.default.post(name: TaskStoreChangeObserver.didChange, object: nil)
                }
            },
            TaskStoreChangeSignal.name as CFString,
            nil,
            .deliverImmediately
        )
    }
}
