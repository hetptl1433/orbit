import Foundation
import WidgetKit

// MARK: - Shared snapshot

/// What the app shares with the Orbit Alerts widget through the App Group.
///
/// The widget can't read calendars, mail or bank data itself, so the app
/// writes the few items that could become alerts. To Dos are not copied: the
/// widget reads them from the shared To Do store, so a change from Siri or the
/// To Do widget shows at once.
struct ImportantAlertsSnapshot: Codable, Equatable {
    struct Event: Codable, Equatable {
        var id: String
        var title: String
        var start: Date
    }

    struct Email: Codable, Equatable {
        var id: String
        var sender: String
        var receivedAt: Date
    }

    struct CardPayment: Codable, Equatable {
        var id: String
        var name: String
        /// yyyy-MM-dd, as the bank reports it.
        var dueDay: String
        var minimumPayment: Double?
        var currencyCode: String
    }

    var events: [Event] = []
    var emails: [Email] = []
    var cardPayments: [CardPayment] = []
    var showsAmounts = true
}

enum ImportantAlertsStore {
    static let storageKey = "orbit.alerts.v1"
    static let widgetKind = "OrbitAlertsWidget"

    static var sharedDefaults: UserDefaults? {
        UserDefaults(suiteName: SharedTaskStore.appGroupID)
    }

    static func load(from defaults: UserDefaults? = sharedDefaults) -> ImportantAlertsSnapshot {
        guard let data = defaults?.data(forKey: storageKey),
              let snapshot = try? JSONDecoder().decode(ImportantAlertsSnapshot.self, from: data)
        else { return ImportantAlertsSnapshot() }
        return snapshot
    }

    /// Saves the snapshot and reloads the widget, but only when something
    /// changed, which keeps the widget inside its daily reload budget.
    @discardableResult
    static func update(
        _ snapshot: ImportantAlertsSnapshot,
        in defaults: UserDefaults? = sharedDefaults,
        reloadsWidget: Bool = true
    ) -> Bool {
        guard let defaults else { return false }
        if let data = defaults.data(forKey: storageKey),
           let current = try? JSONDecoder().decode(ImportantAlertsSnapshot.self, from: data),
           current == snapshot {
            return false
        }
        guard let data = try? JSONEncoder().encode(snapshot) else { return false }
        defaults.set(data, forKey: storageKey)
        if reloadsWidget {
            WidgetCenter.shared.reloadTimelines(ofKind: widgetKind)
        }
        return true
    }
}

// MARK: - Alerts

struct ImportantAlert: Equatable, Identifiable {
    enum Kind: String, Equatable {
        case event, overdueTasks, taskDueSoon, cardPayment, emails
    }

    var id: String
    var kind: Kind
    var title: String
    var detail: String?
    /// Titles, names and senders are hidden while the phone is locked, such
    /// as in StandBy or on an iPad Lock Screen.
    var titleIsPrivate: Bool
    var detailIsPrivate: Bool
    /// The Orbit link a tap opens.
    var route: String
    /// Lower comes first; ties go to the earlier date.
    var rank: Int
    var order: Date

    var symbol: String {
        switch kind {
        case .event: "calendar"
        case .overdueTasks: "exclamationmark.circle.fill"
        case .taskDueSoon: "clock.fill"
        case .cardPayment: "creditcard.fill"
        case .emails: "envelope.badge.fill"
        }
    }
}

/// Which kinds the widget shows. Chosen per widget with Edit Widget.
struct ImportantAlertOptions: Equatable {
    var tasks = true
    var calendar = true
    var email = true
    var cardPayments = true
}

/// Decides what counts as important at a given moment. Pure, so it can be
/// tested and run for every entry of a widget timeline.
enum ImportantAlerts {
    /// An event shows from an hour before it starts...
    static let eventLead: TimeInterval = 60 * 60
    /// ...until ten minutes after.
    static let eventGrace: TimeInterval = 10 * 60
    /// A timed To Do shows two hours before it is due, then as overdue.
    static let taskLead: TimeInterval = 2 * 60 * 60
    /// Important mail stays for a day and a half, the same as the brief.
    static let emailWindow: TimeInterval = 36 * 60 * 60
    /// A card payment shows from three days before its due date.
    static let cardPaymentDays = 3
    /// WidgetKit keeps timelines short.
    static let maximumEntries = 40

    static func make(
        at date: Date,
        tasks: [TaskItem],
        snapshot: ImportantAlertsSnapshot,
        options: ImportantAlertOptions = ImportantAlertOptions(),
        calendar: Calendar = .current
    ) -> [ImportantAlert] {
        var alerts: [ImportantAlert] = []

        if options.calendar {
            for event in snapshot.events
            where event.start.addingTimeInterval(-eventLead) <= date && date < event.start.addingTimeInterval(eventGrace) {
                alerts.append(ImportantAlert(
                    id: "event-\(event.id)-\(Int(event.start.timeIntervalSince1970))",
                    kind: .event,
                    title: event.title,
                    detail: date < event.start ? timeText(event.start, calendar: calendar) : "Now",
                    titleIsPrivate: true,
                    detailIsPrivate: false,
                    route: "orbit://home",
                    rank: 0,
                    order: event.start
                ))
            }
        }

        if options.tasks {
            let open = tasks.filter { !$0.isCompleted }
            // Orbit calls a To Do overdue once its day has passed. A timed one
            // also counts here once its time has passed today.
            let overdue = open
                .filter { task in
                    if task.isOverdue(at: date, calendar: calendar) { return true }
                    guard let due = task.dueDate else { return false }
                    return hasClockTime(due, calendar: calendar) && due <= date
                }
                .sorted { ($0.dueDate ?? .distantPast) < ($1.dueDate ?? .distantPast) }
            if let first = overdue.first {
                alerts.append(ImportantAlert(
                    id: "overdue-tasks",
                    kind: .overdueTasks,
                    title: overdue.count == 1 ? "1 overdue To Do" : "\(overdue.count) overdue To Dos",
                    detail: first.title,
                    titleIsPrivate: false,
                    detailIsPrivate: true,
                    route: overdue.count == 1 ? "orbit://tasks/\(first.id.uuidString)" : "orbit://tasks",
                    rank: 1,
                    order: first.dueDate ?? date
                ))
            }
            for task in open {
                guard let due = task.dueDate,
                      hasClockTime(due, calendar: calendar),
                      date < due, due.timeIntervalSince(date) <= taskLead else { continue }
                alerts.append(ImportantAlert(
                    id: "task-\(task.id.uuidString)",
                    kind: .taskDueSoon,
                    title: task.title,
                    detail: "Due \(timeText(due, calendar: calendar))",
                    titleIsPrivate: true,
                    detailIsPrivate: false,
                    route: "orbit://tasks/\(task.id.uuidString)",
                    rank: 2,
                    order: due
                ))
            }
        }

        if options.cardPayments {
            let today = calendar.startOfDay(for: date)
            for card in snapshot.cardPayments {
                guard let dueDay = day(card.dueDay, calendar: calendar),
                      let days = calendar.dateComponents([.day], from: today, to: dueDay).day,
                      (0...cardPaymentDays).contains(days) else { continue }
                var detail = "Payment due \(dayText(dueDay, daysAway: days, calendar: calendar))"
                var detailIsPrivate = false
                if snapshot.showsAmounts, let minimum = card.minimumPayment, minimum > 0 {
                    detail += " · Min \(minimum.formatted(.currency(code: card.currencyCode)))"
                    detailIsPrivate = true
                }
                alerts.append(ImportantAlert(
                    id: "card-\(card.id)",
                    kind: .cardPayment,
                    title: card.name,
                    detail: detail,
                    titleIsPrivate: true,
                    detailIsPrivate: detailIsPrivate,
                    route: "orbit://finance",
                    rank: days <= 1 ? 3 : 5,
                    order: dueDay
                ))
            }
        }

        if options.email {
            let recent = snapshot.emails
                .filter { $0.receivedAt <= date && date.timeIntervalSince($0.receivedAt) < emailWindow }
            if let newest = recent.map(\.receivedAt).max() {
                var senders: [String] = []
                for email in recent {
                    let sender = email.sender.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !sender.isEmpty, !senders.contains(sender) { senders.append(sender) }
                }
                var detail = senders.prefix(2).joined(separator: ", ")
                if senders.count > 2 { detail += " +\(senders.count - 2)" }
                alerts.append(ImportantAlert(
                    id: "emails",
                    kind: .emails,
                    title: recent.count == 1 ? "1 important email" : "\(recent.count) important emails",
                    detail: detail.isEmpty ? nil : "From \(detail)",
                    titleIsPrivate: false,
                    detailIsPrivate: true,
                    route: "orbit://inbox",
                    rank: 4,
                    order: newest
                ))
            }
        }

        return alerts.sorted { lhs, rhs in
            lhs.rank != rhs.rank ? lhs.rank < rhs.rank : lhs.order < rhs.order
        }
    }

    /// Every moment within the next day when the alerts change: an event
    /// coming up or ending, a To Do coming due or going overdue, mail aging
    /// out, and midnight. The first date is always `now`.
    static func changeDates(
        from now: Date,
        tasks: [TaskItem],
        snapshot: ImportantAlertsSnapshot,
        horizon: TimeInterval = 24 * 60 * 60,
        calendar: Calendar = .current
    ) -> [Date] {
        var dates: Set<Date> = []
        for event in snapshot.events {
            dates.insert(event.start.addingTimeInterval(-eventLead))
            dates.insert(event.start)
            dates.insert(event.start.addingTimeInterval(eventGrace))
        }
        for task in tasks where !task.isCompleted {
            guard let due = task.dueDate, hasClockTime(due, calendar: calendar) else { continue }
            dates.insert(due.addingTimeInterval(-taskLead))
            dates.insert(due)
        }
        for email in snapshot.emails {
            dates.insert(email.receivedAt.addingTimeInterval(emailWindow))
        }
        dates.formUnion(TaskWidgetRefresh.entryDates(from: now, calendar: calendar))

        let end = now.addingTimeInterval(horizon)
        let later = dates.filter { $0 > now && $0 <= end }.sorted()
        return [now] + later.prefix(maximumEntries - 1)
    }

    // MARK: Helpers

    /// A To Do saved for a day without a time is stored at midnight.
    static func hasClockTime(_ date: Date, calendar: Calendar) -> Bool {
        let parts = calendar.dateComponents([.hour, .minute], from: date)
        return parts.hour != 0 || parts.minute != 0
    }

    static func timeText(_ date: Date, calendar: Calendar) -> String {
        var style = Date.FormatStyle(date: .omitted, time: .shortened)
        style.calendar = calendar
        style.timeZone = calendar.timeZone
        return date.formatted(style)
    }

    static func day(_ string: String, calendar: Calendar) -> Date? {
        let parts = string.prefix(10).split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3 else { return nil }
        return calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2]))
    }

    private static func dayText(_ day: Date, daysAway: Int, calendar: Calendar) -> String {
        switch daysAway {
        case 0: return "today"
        case 1: return "tomorrow"
        default:
            var style = Date.FormatStyle().weekday(.wide)
            style.calendar = calendar
            style.timeZone = calendar.timeZone
            return day.formatted(style)
        }
    }
}
