import Combine
import Foundation
import UIKit
import UserNotifications

// MARK: - Settings

/// What each summary notification includes and when it is sent. The values
/// live in standard UserDefaults so Settings can bind them with @AppStorage.
/// Every value here is a default that the owner can change in Settings.
struct DailySummarySettings: Equatable {
    enum Key {
        /// Kept from the first Morning brief switch so its setting carries over.
        static let morningEnabled = "dailyBriefEnabled"
        static let morningMinutes = "orbit.summary.morning.minutes"
        static let morningWeather = "orbit.summary.morning.weather"
        static let morningTasks = "orbit.summary.morning.tasks"
        static let morningCalendar = "orbit.summary.morning.calendar"
        static let morningEmail = "orbit.summary.morning.email"
        static let morningSpending = "orbit.summary.morning.spending"

        static let weeklyEnabled = "orbit.summary.weekly.enabled"
        static let weeklyWeekday = "orbit.summary.weekly.weekday"
        static let weeklyMinutes = "orbit.summary.weekly.minutes"
        static let weeklyComparison = "orbit.summary.weekly.comparison"
        static let weeklyCategories = "orbit.summary.weekly.categories"
        static let weeklyLargest = "orbit.summary.weekly.largest"

        static let monthlyEnabled = "orbit.summary.monthly.enabled"
        static let monthlyDay = "orbit.summary.monthly.day"
        static let monthlyMinutes = "orbit.summary.monthly.minutes"
        static let monthlyComparison = "orbit.summary.monthly.comparison"
        static let monthlyCategories = "orbit.summary.monthly.categories"
        static let monthlyLargest = "orbit.summary.monthly.largest"

        static let showAmounts = "orbit.summary.showAmounts"
    }

    enum Default {
        /// 7:30 AM, as minutes after midnight.
        static let minutes = 7 * 60 + 30
        /// Calendar weekday numbers start at 1 for Sunday, so 2 is Monday.
        static let weekday = 2
        static let monthDay = 1
        /// Days 29 to 31 are missing from some months, so the picker stops at 28.
        static let latestMonthDay = 28
    }

    struct Morning: Equatable {
        var isEnabled = true
        var minutes = Default.minutes
        var includesWeather = true
        var includesTasks = true
        var includesCalendar = true
        var includesEmail = true
        var includesYesterdaySpending = false
    }

    struct Spending: Equatable {
        var isEnabled = true
        /// Weekday (1 is Sunday) for the weekly summary, day of month for the monthly one.
        var day: Int
        var minutes = Default.minutes
        var includesComparison = true
        var includesCategories = true
        var includesLargest = true
    }

    var morning = Morning()
    var weekly = Spending(day: Default.weekday)
    var monthly = Spending(day: Default.monthDay)
    var showsAmounts = true

    static func load(from defaults: UserDefaults = .standard) -> DailySummarySettings {
        func bool(_ key: String, _ fallback: Bool) -> Bool {
            defaults.object(forKey: key) as? Bool ?? fallback
        }
        func int(_ key: String, _ fallback: Int, _ range: ClosedRange<Int>) -> Int {
            guard let value = defaults.object(forKey: key) as? Int else { return fallback }
            return min(max(value, range.lowerBound), range.upperBound)
        }
        let minutesRange = 0...(24 * 60 - 1)
        return DailySummarySettings(
            morning: Morning(
                isEnabled: bool(Key.morningEnabled, true),
                minutes: int(Key.morningMinutes, Default.minutes, minutesRange),
                includesWeather: bool(Key.morningWeather, true),
                includesTasks: bool(Key.morningTasks, true),
                includesCalendar: bool(Key.morningCalendar, true),
                includesEmail: bool(Key.morningEmail, true),
                includesYesterdaySpending: bool(Key.morningSpending, false)
            ),
            weekly: Spending(
                isEnabled: bool(Key.weeklyEnabled, true),
                day: int(Key.weeklyWeekday, Default.weekday, 1...7),
                minutes: int(Key.weeklyMinutes, Default.minutes, minutesRange),
                includesComparison: bool(Key.weeklyComparison, true),
                includesCategories: bool(Key.weeklyCategories, true),
                includesLargest: bool(Key.weeklyLargest, true)
            ),
            monthly: Spending(
                isEnabled: bool(Key.monthlyEnabled, true),
                day: int(Key.monthlyDay, Default.monthDay, 1...Default.latestMonthDay),
                minutes: int(Key.monthlyMinutes, Default.minutes, minutesRange),
                includesComparison: bool(Key.monthlyComparison, true),
                includesCategories: bool(Key.monthlyCategories, true),
                includesLargest: bool(Key.monthlyLargest, true)
            ),
            showsAmounts: bool(Key.showAmounts, true)
        )
    }

    var usesSpendingData: Bool {
        weekly.isEnabled || monthly.isEnabled || (morning.isEnabled && morning.includesYesterdaySpending)
    }
}

// MARK: - Inputs and output

/// Everything a summary reads, taken from what the app already has on the
/// device. Nothing here fetches.
struct DailySummaryInputs {
    var tasks: [TaskItem] = []
    /// Nil when no calendar is connected or none has loaded yet.
    var events: [UnifiedCalendarEvent]?
    /// The unread important mail from the last inbox scan. Nil when no mailbox
    /// is connected.
    var importantEmails: [InboxMessage]?
    var finance: FinanceOverview?
    /// When the finance data on the device was last refreshed.
    var financeAsOf: Date?
    var firstName: String?
    /// The saved Apple Weather days. Only one fetched within a day of the
    /// brief is used.
    var forecasts: [MorningForecast] = []
}

struct SummaryNotification: Equatable {
    enum Kind: String { case morning, weekly, monthly }

    var kind: Kind
    var fireDate: Date
    var title: String
    var body: String
    /// The Orbit link a tap opens.
    var route: String

    var identifier: String {
        "\(DailySummaryScheduler.identifierPrefix)\(kind.rawValue)-\(Int(fireDate.timeIntervalSince1970))"
    }
}

// MARK: - Planning

/// Decides which summary notifications to schedule and what each one says.
/// Pure, so the whole schedule can be tested without notifications.
enum DailySummaryPlanner {
    /// iOS keeps at most 64 pending notifications per app, shared with To Do
    /// alerts, so the schedule only looks a week ahead. Every app launch,
    /// background refresh and data change rebuilds it.
    static let morningDaysAhead = 7
    static let spendingOccurrencesAhead = 2

    static func plan(
        now: Date,
        settings: DailySummarySettings,
        inputs: DailySummaryInputs,
        calendar: Calendar = .current
    ) -> [SummaryNotification] {
        var result: [SummaryNotification] = []

        if settings.morning.isEnabled {
            let dates = nextDates(
                matching: timeComponents(settings.morning.minutes),
                after: now,
                count: morningDaysAhead,
                calendar: calendar
            )
            for (index, fireDate) in dates.enumerated() {
                result.append(MorningBriefBuilder.notification(
                    firingAt: fireDate,
                    settings: settings,
                    inputs: inputs,
                    // Mail and yesterday's spending go stale quickly, so only
                    // the next brief carries them. Later ones are rebuilt first
                    // whenever Orbit runs.
                    isNext: index == 0,
                    calendar: calendar
                ))
            }
        }

        if let finance = inputs.finance {
            if settings.weekly.isEnabled {
                var components = timeComponents(settings.weekly.minutes)
                components.weekday = settings.weekly.day
                for fireDate in nextDates(matching: components, after: now, count: spendingOccurrencesAhead, calendar: calendar) {
                    result.append(SpendingSummaryBuilder.notification(
                        kind: .weekly,
                        firingAt: fireDate,
                        overview: finance,
                        dataAsOf: inputs.financeAsOf,
                        options: settings.weekly,
                        showsAmounts: settings.showsAmounts,
                        calendar: calendar
                    ))
                }
            }
            if settings.monthly.isEnabled {
                var components = timeComponents(settings.monthly.minutes)
                components.day = settings.monthly.day
                for fireDate in nextDates(matching: components, after: now, count: spendingOccurrencesAhead, calendar: calendar) {
                    result.append(SpendingSummaryBuilder.notification(
                        kind: .monthly,
                        firingAt: fireDate,
                        overview: finance,
                        dataAsOf: inputs.financeAsOf,
                        options: settings.monthly,
                        showsAmounts: settings.showsAmounts,
                        calendar: calendar
                    ))
                }
            }
        }

        return result.sorted { $0.fireDate < $1.fireDate }
    }

    /// The next spending summary, used to time the background refresh.
    static func nextSpendingDate(
        after now: Date,
        settings: DailySummarySettings,
        calendar: Calendar = .current
    ) -> Date? {
        var candidates: [Date] = []
        if settings.weekly.isEnabled {
            var components = timeComponents(settings.weekly.minutes)
            components.weekday = settings.weekly.day
            candidates += nextDates(matching: components, after: now, count: 1, calendar: calendar)
        }
        if settings.monthly.isEnabled {
            var components = timeComponents(settings.monthly.minutes)
            components.day = settings.monthly.day
            candidates += nextDates(matching: components, after: now, count: 1, calendar: calendar)
        }
        if settings.morning.isEnabled, settings.morning.includesYesterdaySpending {
            candidates += nextDates(
                matching: timeComponents(settings.morning.minutes),
                after: now,
                count: 1,
                calendar: calendar
            )
        }
        return candidates.min()
    }

    /// The next summary of any kind.
    static func nextDate(
        after now: Date,
        settings: DailySummarySettings,
        hasFinance: Bool,
        calendar: Calendar = .current
    ) -> Date? {
        var candidates: [Date] = []
        if settings.morning.isEnabled {
            candidates += nextDates(
                matching: timeComponents(settings.morning.minutes),
                after: now,
                count: 1,
                calendar: calendar
            )
        }
        if hasFinance, let spending = nextSpendingDate(after: now, settings: settings, calendar: calendar) {
            candidates.append(spending)
        }
        return candidates.min()
    }

    static func timeComponents(_ minutes: Int) -> DateComponents {
        DateComponents(hour: minutes / 60, minute: minutes % 60, second: 0)
    }

    /// `.nextTime` moves a time that a clock change skips (such as 2:30 AM
    /// on the night clocks go forward) to the first moment after the gap.
    static func nextDates(
        matching components: DateComponents,
        after now: Date,
        count: Int,
        calendar: Calendar
    ) -> [Date] {
        var dates: [Date] = []
        var cursor = now
        while dates.count < count,
              let next = calendar.nextDate(after: cursor, matching: components, matchingPolicy: .nextTime) {
            dates.append(next)
            cursor = next
        }
        return dates
    }
}

// MARK: - Morning brief

enum MorningBriefBuilder {
    static func notification(
        firingAt fireDate: Date,
        settings: DailySummarySettings,
        inputs: DailySummaryInputs,
        isNext: Bool,
        calendar: Calendar = .current
    ) -> SummaryNotification {
        var lines: [String] = []
        let options = settings.morning

        if options.includesWeather,
           let forecast = MorningForecast.forBrief(at: fireDate, in: inputs.forecasts) {
            lines.append(weatherLine(forecast, at: fireDate, calendar: calendar))
        }
        if options.includesTasks {
            lines.append(tasksLine(inputs.tasks, at: fireDate, calendar: calendar))
        }
        if options.includesCalendar, let events = inputs.events,
           let line = eventsLine(events, at: fireDate, calendar: calendar) {
            lines.append(line)
        }
        if options.includesEmail, isNext, let emails = inputs.importantEmails,
           let line = emailLine(emails) {
            lines.append(line)
        }
        if options.includesYesterdaySpending, settings.showsAmounts, isNext,
           let finance = inputs.finance,
           let line = yesterdaySpendingLine(finance, dataAsOf: inputs.financeAsOf, at: fireDate, calendar: calendar) {
            lines.append(line)
        }
        if lines.isEmpty {
            lines.append("Open Orbit to plan your day.")
        }

        let name = inputs.firstName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return SummaryNotification(
            kind: .morning,
            fireDate: fireDate,
            title: name.isEmpty ? "Good morning" : "Good morning, \(name)",
            body: lines.joined(separator: "\n"),
            route: "orbit://home"
        )
    }

    static func tasksLine(_ tasks: [TaskItem], at date: Date, calendar: Calendar) -> String {
        let open = tasks.filter { !$0.isCompleted }
        let dueToday = open
            .filter { $0.isDueToday(at: date, calendar: calendar) }
            .sorted { ($0.dueDate ?? .distantFuture) < ($1.dueDate ?? .distantFuture) }
        let overdue = open.filter { $0.isOverdue(at: date, calendar: calendar) }.count

        guard !dueToday.isEmpty || overdue > 0 else { return "No To Dos due today." }
        var counts: [String] = []
        if !dueToday.isEmpty { counts.append(plural(dueToday.count, "To Do", "To Dos") + " today") }
        if overdue > 0 {
            counts.append(dueToday.isEmpty ? plural(overdue, "overdue To Do", "overdue To Dos") : "\(overdue) overdue")
        }
        var line = counts.joined(separator: ", ")
        if let first = dueToday.first {
            line += ". First: \(clipped(first.title))"
            if let due = first.dueDate, hasClockTime(due, calendar: calendar) {
                line += " at \(timeText(due, calendar: calendar))"
            }
        }
        return line
    }

    /// Only mentions events that are still ahead when the brief arrives.
    /// Calendars load a limited window, so it never claims a day is free.
    static func eventsLine(_ events: [UnifiedCalendarEvent], at date: Date, calendar: Calendar) -> String? {
        let startOfDay = calendar.startOfDay(for: date)
        guard let endOfDay = calendar.date(byAdding: .day, value: 1, to: startOfDay) else { return nil }
        let today = events
            .filter { event in
                let end = event.end ?? event.start.addingTimeInterval(event.isAllDay ? 86_400 : 3_600)
                return event.start < endOfDay && end > max(startOfDay, date)
            }
            .sorted { $0.start < $1.start }
        guard !today.isEmpty else { return nil }

        let timed = today.filter { !$0.isAllDay }
        let count = plural(today.count, "event", "events")
        if let first = timed.first {
            return "\(count). First: \(clipped(first.title)) at \(timeText(first.start, calendar: calendar))"
        }
        return "\(count). All day: \(clipped(today[0].title))"
    }

    static func emailLine(_ emails: [InboxMessage]) -> String? {
        guard !emails.isEmpty else { return nil }
        var senders: [String] = []
        for email in emails {
            let sender = clipped(email.sender, to: 28)
            if !sender.isEmpty, !senders.contains(sender) { senders.append(sender) }
        }
        let shown = senders.prefix(2)
        var line = plural(emails.count, "important email", "important emails")
        if !shown.isEmpty {
            line += ": " + shown.joined(separator: ", ")
            if senders.count > shown.count { line += " and others" }
        }
        return line
    }

    static func yesterdaySpendingLine(
        _ overview: FinanceOverview,
        dataAsOf: Date?,
        at date: Date,
        calendar: Calendar
    ) -> String? {
        let today = calendar.startOfDay(for: date)
        // Yesterday is only complete once the data was refreshed after it ended.
        guard let dataAsOf, dataAsOf >= today,
              let yesterday = calendar.date(byAdding: .day, value: -1, to: today) else { return nil }
        let day = SpendingSummary.dayString(yesterday, calendar: calendar)
        let code = overview.currencyCode.uppercased()
        // Yesterday's card charges are often still pending, so they count here.
        let spending = overview.recentTransactions.filter {
            $0.date == day
                && $0.direction == .outflow
                && $0.countsAsSpending
                && $0.currencyCode.caseInsensitiveCompare(code) == .orderedSame
        }
        guard !spending.isEmpty else { return "No card spending yesterday." }
        let total = spending.reduce(0) { $0 + $1.amount }
        let pending = spending.contains(where: \.pending) ? ", some still pending" : ""
        return "Spent \(SpendingSummary.money(total, code: code)) yesterday\(pending)."
    }

    static func plural(_ count: Int, _ one: String, _ many: String) -> String {
        "\(count) \(count == 1 ? one : many)"
    }

    static func clipped(_ text: String, to length: Int = 40) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count > length else { return trimmed }
        return String(trimmed.prefix(length - 1)) + "…"
    }

    /// A To Do saved for a day without a time is stored at midnight.
    private static func hasClockTime(_ date: Date, calendar: Calendar) -> Bool {
        let parts = calendar.dateComponents([.hour, .minute], from: date)
        return parts.hour != 0 || parts.minute != 0
    }

    static func timeText(_ date: Date, calendar: Calendar) -> String {
        var style = Date.FormatStyle(date: .omitted, time: .shortened)
        style.calendar = calendar
        style.timeZone = calendar.timeZone
        return date.formatted(style)
    }
}

// MARK: - Spending summaries

struct SpendingSummary: Equatable {
    struct Line: Equatable {
        var name: String
        var amount: Double
    }

    var currencyCode: String
    var total: Double
    var transactionCount: Int
    /// The data on the device ends before the period does.
    var isPartial: Bool
    /// Nil when the period is partial or the data does not reach back far enough.
    var previousTotal: Double?
    var categories: [Line]
    var largest: Line?

    /// Uses the same rules as the Finance tab: posted purchases in the main
    /// currency, without transfers, card payments or refunds. Returns nil when
    /// the device has no data for any part of the period.
    static func make(
        overview: FinanceOverview,
        period: DateInterval,
        previous: DateInterval?,
        dataAsOf: Date?,
        calendar: Calendar
    ) -> SpendingSummary? {
        guard let dataAsOf, dataAsOf > period.start else { return nil }
        let code = overview.currencyCode.uppercased()
        let all = overview.recentTransactions
        let spending = all.filter {
            !$0.pending
                && $0.direction == .outflow
                && $0.countsAsSpending
                && $0.currencyCode.caseInsensitiveCompare(code) == .orderedSame
        }

        let inPeriod = transactions(spending, in: period, calendar: calendar)
        let isPartial = dataAsOf < period.end

        var previousTotal: Double?
        if !isPartial, let previous,
           let earliest = all.map(\.date).min(),
           earliest <= dayString(previous.start, calendar: calendar) {
            previousTotal = transactions(spending, in: previous, calendar: calendar)
                .reduce(0) { $0 + $1.amount }
        }

        var byCategory: [String: Double] = [:]
        for transaction in inPeriod {
            byCategory[transaction.displayCategory, default: 0] += transaction.amount
        }
        let categories: [Line] = byCategory
            .map { (entry: (key: String, value: Double)) -> Line in Line(name: entry.key, amount: entry.value) }
            .sorted(by: Self.isLarger)
        let largest: Line? = inPeriod
            .map { (transaction: FinanceTransaction) -> Line in
                Line(name: transaction.displayName, amount: transaction.amount)
            }
            .sorted(by: Self.isLarger)
            .first

        return SpendingSummary(
            currencyCode: code,
            total: inPeriod.reduce(0) { $0 + $1.amount },
            transactionCount: inPeriod.count,
            isPartial: isPartial,
            previousTotal: previousTotal,
            categories: categories,
            largest: largest
        )
    }

    /// Bigger amount first; equal amounts by name, so the order is stable.
    private static func isLarger(_ lhs: Line, _ rhs: Line) -> Bool {
        if lhs.amount != rhs.amount { return lhs.amount > rhs.amount }
        return lhs.name < rhs.name
    }

    private static func transactions(
        _ values: [FinanceTransaction],
        in interval: DateInterval,
        calendar: Calendar
    ) -> [FinanceTransaction] {
        let start = dayString(interval.start, calendar: calendar)
        let end = dayString(interval.end, calendar: calendar)
        return values.filter { $0.date >= start && $0.date < end }
    }

    /// Finance providers send transaction days as `yyyy-MM-dd`.
    static func dayString(_ date: Date, calendar: Calendar) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    static func money(_ amount: Double, code: String) -> String {
        amount.formatted(.currency(code: code).precision(.fractionLength(amount < 100 ? 2 : 0)))
    }
}

enum SpendingSummaryBuilder {
    /// The weekly summary covers the 7 days before the day it arrives. The
    /// monthly one covers the calendar month before the month it arrives in.
    static func period(
        for kind: SummaryNotification.Kind,
        firingAt fireDate: Date,
        calendar: Calendar
    ) -> (current: DateInterval, previous: DateInterval)? {
        let day = calendar.startOfDay(for: fireDate)
        switch kind {
        case .weekly:
            guard let start = calendar.date(byAdding: .day, value: -7, to: day),
                  let previousStart = calendar.date(byAdding: .day, value: -14, to: day) else { return nil }
            return (DateInterval(start: start, end: day), DateInterval(start: previousStart, end: start))
        case .monthly:
            guard let monthStart = calendar.date(from: calendar.dateComponents([.year, .month], from: day)),
                  let start = calendar.date(byAdding: .month, value: -1, to: monthStart),
                  let previousStart = calendar.date(byAdding: .month, value: -2, to: monthStart) else { return nil }
            return (DateInterval(start: start, end: monthStart), DateInterval(start: previousStart, end: start))
        case .morning:
            return nil
        }
    }

    static func notification(
        kind: SummaryNotification.Kind,
        firingAt fireDate: Date,
        overview: FinanceOverview,
        dataAsOf: Date?,
        options: DailySummarySettings.Spending,
        showsAmounts: Bool,
        calendar: Calendar = .current
    ) -> SummaryNotification {
        guard let periods = period(for: kind, firingAt: fireDate, calendar: calendar) else {
            return SummaryNotification(kind: kind, fireDate: fireDate, title: "Spending", body: "", route: "orbit://finance")
        }
        let label = periodLabel(kind, periods.current, calendar: calendar)
        let previousLabel = kind == .weekly
            ? "the week before"
            : monthName(periods.previous.start, calendar: calendar)
        let title = kind == .weekly ? "Weekly spending" : "\(label) spending"
        let summary = SpendingSummary.make(
            overview: overview,
            period: periods.current,
            previous: options.includesComparison ? periods.previous : nil,
            dataAsOf: dataAsOf,
            calendar: calendar
        )

        guard let summary else {
            return SummaryNotification(
                kind: kind,
                fireDate: fireDate,
                title: title,
                body: "Open Orbit to update your spending for \(label).",
                route: "orbit://finance"
            )
        }

        var lines = [headline(summary, label: label, previousLabel: previousLabel, showsAmounts: showsAmounts)]
        if options.includesCategories, !summary.categories.isEmpty {
            let top = summary.categories.prefix(3)
            if showsAmounts {
                let code = summary.currencyCode
                let parts: [String] = top.map { (line: SpendingSummary.Line) -> String in
                    "\(line.name) \(SpendingSummary.money(line.amount, code: code))"
                }
                lines.append("Top: " + parts.joined(separator: " · "))
            } else {
                lines.append("Most went to \(top.map(\.name).formatted(.list(type: .and))).")
            }
        }
        if options.includesLargest, let largest = summary.largest {
            let name = MorningBriefBuilder.clipped(largest.name, to: 30)
            if showsAmounts {
                let amount = SpendingSummary.money(largest.amount, code: summary.currencyCode)
                lines.append("Biggest: \(name) \(amount)")
            } else {
                lines.append("Biggest charge: \(name)")
            }
        }

        return SummaryNotification(
            kind: kind,
            fireDate: fireDate,
            title: title,
            body: lines.joined(separator: "\n"),
            route: "orbit://finance"
        )
    }

    private static func headline(
        _ summary: SpendingSummary,
        label: String,
        previousLabel: String,
        showsAmounts: Bool
    ) -> String {
        let span = summary.isPartial ? "\(label) so far" : label
        guard summary.transactionCount > 0 else { return "No card spending recorded for \(span)." }
        let code = summary.currencyCode

        var comparison = ""
        if let previous = summary.previousTotal, previous > 0 {
            let difference = summary.total - previous
            let percent = Int((abs(difference) / previous * 100).rounded())
            if percent < 3 {
                comparison = "about the same as \(previousLabel)"
            } else if showsAmounts {
                let amount = SpendingSummary.money(abs(difference), code: code)
                comparison = difference > 0
                    ? "\(amount) more than \(previousLabel)"
                    : "\(amount) less than \(previousLabel)"
            } else {
                comparison = difference > 0
                    ? "up \(percent)% on \(previousLabel)"
                    : "down \(percent)% from \(previousLabel)"
            }
        }

        if showsAmounts {
            let total = "\(span): \(SpendingSummary.money(summary.total, code: code)) spent"
            return comparison.isEmpty ? total + "." : "\(total), \(comparison)."
        }
        if !comparison.isEmpty { return "\(span): spending was \(comparison)." }
        return "\(span): \(MorningBriefBuilder.plural(summary.transactionCount, "purchase", "purchases"))."
    }

    static func periodLabel(
        _ kind: SummaryNotification.Kind,
        _ interval: DateInterval,
        calendar: Calendar
    ) -> String {
        switch kind {
        case .monthly:
            return monthName(interval.start, calendar: calendar)
        case .weekly, .morning:
            let formatter = DateIntervalFormatter()
            formatter.calendar = calendar
            formatter.timeZone = calendar.timeZone
            formatter.dateTemplate = "MMMd"
            let lastDay = calendar.date(byAdding: .day, value: -1, to: interval.end) ?? interval.end
            return formatter.string(from: interval.start, to: lastDay)
        }
    }

    static func monthName(_ date: Date, calendar: Calendar) -> String {
        var style = Date.FormatStyle().month(.wide)
        style.calendar = calendar
        style.timeZone = calendar.timeZone
        return date.formatted(style)
    }
}

// MARK: - Scheduling

/// Writes the planned summaries to the notification center, replacing the
/// ones it wrote before.
@MainActor
final class DailySummaryScheduler {
    static let shared = DailySummaryScheduler()
    nonisolated static let identifierPrefix = "orbit-summary-"
    nonisolated static let categoryIdentifier = "orbit-summary"
    /// The repeating, fixed-text brief from an earlier version.
    private static let legacyIdentifier = "daily-brief"

    private let center = UNUserNotificationCenter.current()
    private var lastApplied: [SummaryNotification]?
    private var queued: [SummaryNotification]?
    private var isApplying = false
    private var registeredCategory = false

    func apply(_ plan: [SummaryNotification]) async {
        queued = plan
        guard !isApplying else { return }
        isApplying = true
        defer { isApplying = false }
        while let next = queued {
            queued = nil
            await write(next)
        }
    }

    private func write(_ plan: [SummaryNotification]) async {
        let settings = await center.notificationSettings()
        let allowed: Set<UNAuthorizationStatus> = [.authorized, .provisional, .ephemeral]
        guard allowed.contains(settings.authorizationStatus) else {
            // Nothing can be shown. Clear what is pending so a later yes starts clean.
            await removeScheduled()
            lastApplied = nil
            return
        }
        guard plan != lastApplied else { return }

        await registerCategoryIfNeeded()
        await removeScheduled()
        for item in plan {
            let content = UNMutableNotificationContent()
            content.title = item.title
            content.body = item.body
            content.sound = .default
            content.categoryIdentifier = Self.categoryIdentifier
            content.threadIdentifier = "orbit-summary-\(item.kind.rawValue)"
            content.userInfo = ["orbitURL": item.route]
            // No time zone: the time follows the phone, so 7:30 stays 7:30
            // after travel or a clock change.
            let components = Calendar.current.dateComponents(
                [.year, .month, .day, .hour, .minute],
                from: item.fireDate
            )
            let request = UNNotificationRequest(
                identifier: item.identifier,
                content: content,
                trigger: UNCalendarNotificationTrigger(dateMatching: components, repeats: false)
            )
            try? await center.add(request)
        }
        lastApplied = plan
    }

    private func removeScheduled() async {
        let pending = await center.pendingNotificationRequests()
        let ours = pending
            .map(\.identifier)
            .filter { $0.hasPrefix(Self.identifierPrefix) || $0 == Self.legacyIdentifier }
        center.removePendingNotificationRequests(withIdentifiers: ours)
    }

    /// With Lock Screen previews hidden, iOS shows this instead of amounts and
    /// email senders.
    private func registerCategoryIfNeeded() async {
        guard !registeredCategory else { return }
        registeredCategory = true
        let category = UNNotificationCategory(
            identifier: Self.categoryIdentifier,
            actions: [],
            intentIdentifiers: [],
            hiddenPreviewsBodyPlaceholder: "Your Orbit summary is ready",
            options: []
        )
        let existing = await center.notificationCategories()
        center.setNotificationCategories(
            existing.filter { $0.identifier != Self.categoryIdentifier }.union([category])
        )
    }
}

/// Keeps the schedule in step with the app's data. It rebuilds a couple of
/// seconds after To Dos, calendar, inbox, finance or settings change, when the
/// app goes to the background, and after each background refresh.
@MainActor
final class DailySummaryCoordinator {
    static let shared = DailySummaryCoordinator()

    private weak var app: AppState?
    private var observers: Set<AnyCancellable> = []
    /// The last data seen from each source. A refresh briefly empties a source
    /// while it loads, and a schedule built in that moment (for example right
    /// as the app goes to the background) must not lose its lines.
    private var lastEvents: [UnifiedCalendarEvent]?
    private var lastEmails: [InboxMessage]?
    private var lastFinance: FinanceOverview?
    private var lastFinanceAsOf: Date?

    func start(app: AppState) {
        guard self.app == nil else { return }
        self.app = app
        let changes: [AnyPublisher<Void, Never>] = [
            app.tasks.$tasks.map { _ in () }.eraseToAnyPublisher(),
            app.$calendarState.map { _ in () }.eraseToAnyPublisher(),
            app.inbox.$state.map { _ in () }.eraseToAnyPublisher(),
            app.finance.$state.map { _ in () }.eraseToAnyPublisher(),
            app.$user.map { _ in () }.eraseToAnyPublisher(),
            MorningWeatherService.shared.$forecasts.map { _ in () }.eraseToAnyPublisher(),
            NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification)
                .map { _ in () }.eraseToAnyPublisher(),
            NotificationCenter.default.publisher(for: UIApplication.significantTimeChangeNotification)
                .map { _ in () }.eraseToAnyPublisher()
        ]
        Publishers.MergeMany(changes)
            .debounce(for: .seconds(2), scheduler: DispatchQueue.main)
            .sink { [weak self] in
                Task { await self?.reschedule() }
            }
            .store(in: &observers)
    }

    func reschedule(now: Date = .now) async {
        guard let app else { return }
        let settings = DailySummarySettings.load()
        let inputs = steadyInputs(app.dailySummaryInputs(now: now), app: app)
        // The Alerts widget reads from the same steady data, so a refresh in
        // progress never blanks it.
        ImportantAlertsStore.update(ImportantAlertsSnapshot(inputs: inputs, showsAmounts: settings.showsAmounts, now: now))
        let plan = DailySummaryPlanner.plan(now: now, settings: settings, inputs: inputs)
        await DailySummaryScheduler.shared.apply(plan)
    }

    private func steadyInputs(_ fresh: DailySummaryInputs, app: AppState) -> DailySummaryInputs {
        var inputs = fresh
        if app.connections.calendarConnected, Self.isLoading(app.calendarState) {
            inputs.events = lastEvents
        } else {
            lastEvents = inputs.events
        }
        if app.connections.emailConnected, Self.isLoading(app.inbox.state) {
            inputs.importantEmails = lastEmails
        } else {
            lastEmails = inputs.importantEmails
        }
        if app.finance.isBackendConfigured, Self.isLoading(app.finance.state) {
            inputs.finance = lastFinance
            inputs.financeAsOf = lastFinanceAsOf
        } else {
            lastFinance = inputs.finance
            lastFinanceAsOf = inputs.financeAsOf
        }
        return inputs
    }

    /// Idle, loading and failed are passing states; empty and disconnected
    /// are real answers.
    private static func isLoading<Value: Equatable>(_ state: LoadState<Value>) -> Bool {
        switch state {
        case .idle, .loading, .failed: true
        case .loaded, .empty, .disconnected: false
        }
    }

    /// Captures changes from this session before iOS suspends the app.
    func appDidEnterBackground() {
        let backgroundTask = BackgroundTaskToken()
        backgroundTask.begin()
        Task {
            await reschedule()
            backgroundTask.end()
        }
    }

    /// Orbit came on screen: freshen the weather, then rebuild the schedule.
    func appBecameActive() async {
        let mayAsk = app.map { $0.phase == .authenticated && !$0.isPrioritizingQuickTaskCapture } ?? false
        await MorningWeatherService.shared.appBecameActive(mayAsk: mayAsk)
        await reschedule()
    }

    /// Runs in a background refresh. Spending summaries need fresh bank data
    /// and the brief needs a fresh forecast, so each is fetched when its
    /// summary is due within the next 12 hours.
    func backgroundRefresh(now: Date = .now) async {
        guard let app else { return }
        let settings = DailySummarySettings.load()
        let soon = now.addingTimeInterval(12 * 60 * 60)
        if app.finance.isBackendConfigured,
           let next = DailySummaryPlanner.nextSpendingDate(after: now, settings: settings),
           next < soon {
            await app.finance.load(showLoading: false)
        }
        if settings.morning.isEnabled, settings.morning.includesWeather,
           let brief = DailySummaryPlanner.nextDates(
               matching: DailySummaryPlanner.timeComponents(settings.morning.minutes),
               after: now,
               count: 1,
               calendar: .current
           ).first,
           brief < soon {
            await MorningWeatherService.shared.refreshForecastIfNeeded(now: now)
        }
        await reschedule(now: now)
    }

    /// When to ask iOS for the next background refresh: about an hour before
    /// the next summary, so it can carry fresh data, but no later than the
    /// usual four hours.
    func preferredRefreshDate(now: Date = .now) -> Date {
        let usual = now.addingTimeInterval(4 * 60 * 60)
        let settings = DailySummarySettings.load()
        guard let next = DailySummaryPlanner.nextDate(
            after: now,
            settings: settings,
            hasFinance: app?.finance.state.value != nil
        ) else { return usual }
        let beforeNext = next.addingTimeInterval(-60 * 60)
        guard beforeNext > now.addingTimeInterval(15 * 60) else { return usual }
        return min(usual, beforeNext)
    }
}

/// Asks iOS for a few seconds to finish the schedule after Orbit leaves the
/// screen. Both the expiry handler and the finished work end it, once.
private final class BackgroundTaskToken: @unchecked Sendable {
    private let lock = NSLock()
    private var identifier = UIBackgroundTaskIdentifier.invalid

    @MainActor
    func begin() {
        let id = UIApplication.shared.beginBackgroundTask(withName: "Orbit summaries") { [self] in
            end()
        }
        lock.lock()
        identifier = id
        lock.unlock()
    }

    func end() {
        lock.lock()
        let id = identifier
        identifier = .invalid
        lock.unlock()
        guard id != .invalid else { return }
        DispatchQueue.main.async { UIApplication.shared.endBackgroundTask(id) }
    }
}

extension AppState {
    /// Mail counts as important when the last scan flagged it and it is
    /// unread and recent. The scan itself (and its OpenAI use) is unchanged.
    func dailySummaryInputs(now: Date = .now) -> DailySummaryInputs {
        let recentMail = now.addingTimeInterval(-36 * 60 * 60)
        let important: [InboxMessage]? = connections.emailConnected
            ? (inbox.state.value ?? [])
                .filter { message in
                    !message.isRead
                        && message.receivedAt > recentMail
                        && (message.importance == .high || message.actionRequired || message.section == .needsAction)
                }
                .sorted { lhs, rhs in
                    lhs.importance != rhs.importance
                        ? lhs.importance > rhs.importance
                        : lhs.receivedAt > rhs.receivedAt
                }
            : nil
        return DailySummaryInputs(
            tasks: tasks.tasks,
            events: connections.calendarConnected ? calendarState.value : nil,
            importantEmails: important,
            finance: finance.state.value,
            financeAsOf: finance.snapshotDate,
            firstName: user?.firstName,
            forecasts: MorningWeatherService.shared.forecasts
        )
    }
}

extension ImportantAlertsSnapshot {
    /// What the Alerts widget gets from the app: timed events in the next day
    /// and a half, the important unread mail the brief uses, and credit card
    /// payments the bank reports as due. To Dos come from the shared store.
    init(inputs: DailySummaryInputs, showsAmounts: Bool, now: Date) {
        let horizon = now.addingTimeInterval(36 * 60 * 60)
        let events = (inputs.events ?? [])
            .filter { event in
                !event.isAllDay
                    && event.start < horizon
                    && event.start.addingTimeInterval(ImportantAlerts.eventGrace) > now
            }
            .sorted { $0.start < $1.start }
            .prefix(20)
            .map { Event(id: $0.id, title: $0.title, start: $0.start) }
        let emails = (inputs.importantEmails ?? [])
            .prefix(10)
            .map { Email(id: $0.id, sender: $0.sender, receivedAt: $0.receivedAt) }
        let cards = (inputs.finance?.accounts ?? []).compactMap { account -> CardPayment? in
            // A card with nothing owed, or no payment due, needs no alert.
            guard account.kind == .creditCard,
                  account.currentBalance > 0,
                  let liability = account.liability,
                  let due = liability.nextPaymentDueDate, !due.isEmpty,
                  (liability.minimumPayment ?? 1) > 0 else { return nil }
            return CardPayment(
                id: account.id,
                name: account.maskedName,
                dueDay: String(due.prefix(10)),
                minimumPayment: liability.minimumPayment,
                currencyCode: account.currencyCode
            )
        }
        self.init(events: Array(events), emails: Array(emails), cardPayments: cards, showsAmounts: showsAmounts)
    }
}
