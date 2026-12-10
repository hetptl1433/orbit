import Foundation
import XCTest
@testable import JobRadar

final class DailySummaryTests: XCTestCase {
    private var calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/New_York")!
        calendar.locale = Locale(identifier: "en_US")
        return calendar
    }()

    // MARK: Morning brief

    func testMorningBriefsRunAWeekAheadAtTheChosenTime() throws {
        let now = try date(2026, 12, 10, 15, 24)

        let plan = DailySummaryPlanner.plan(
            now: now,
            settings: DailySummarySettings(),
            inputs: DailySummaryInputs(firstName: "Het"),
            calendar: calendar
        )

        XCTAssertEqual(plan.count, 7)
        XCTAssertEqual(plan.first?.fireDate, try date(2026, 12, 11, 7, 30))
        for item in plan {
            XCTAssertEqual(item.kind, .morning)
            XCTAssertEqual(calendar.component(.hour, from: item.fireDate), 7)
            XCTAssertEqual(calendar.component(.minute, from: item.fireDate), 30)
            XCTAssertEqual(item.title, "Good morning, Het")
            XCTAssertEqual(item.route, "orbit://home")
        }
        XCTAssertEqual(Set(plan.map(\.identifier)).count, plan.count)
    }

    func testTodaysBriefIsStillScheduledBeforeItsTime() throws {
        let plan = DailySummaryPlanner.plan(
            now: try date(2026, 12, 10, 6, 0),
            settings: DailySummarySettings(),
            inputs: DailySummaryInputs(),
            calendar: calendar
        )

        XCTAssertEqual(plan.first?.fireDate, try date(2026, 12, 10, 7, 30))
        XCTAssertEqual(plan.first?.title, "Good morning")
    }

    func testBriefCountsTodayAndOverdueAndNamesTheFirstTimedToDo() throws {
        let fire = try date(2026, 12, 11, 7, 30)
        let tasks = [
            TaskItem(title: "Gym", dueDate: try date(2026, 12, 11, 14, 0)),
            TaskItem(title: "Call Sam", dueDate: try date(2026, 12, 11, 9, 0)),
            TaskItem(title: "Pay rent", dueDate: try date(2026, 12, 9, 12, 0)),
            TaskItem(title: "Already done", dueDate: try date(2026, 12, 11, 8, 0), isCompleted: true),
            TaskItem(title: "Someday")
        ]

        let line = MorningBriefBuilder.tasksLine(tasks, at: fire, calendar: calendar)

        XCTAssertTrue(line.hasPrefix("2 To Dos today, 1 overdue. First: Call Sam at 9"), line)
    }

    func testBriefWithNothingDueSaysSo() throws {
        let line = MorningBriefBuilder.tasksLine(
            [TaskItem(title: "Someday")],
            at: try date(2026, 12, 11, 7, 30),
            calendar: calendar
        )
        XCTAssertEqual(line, "No To Dos due today.")
    }

    func testEventsSkipWhatHasEndedAndNeverClaimAFreeDay() throws {
        let fire = try date(2026, 12, 11, 7, 30)
        let events = [
            event("Early run", start: try date(2026, 12, 11, 6, 0), end: try date(2026, 12, 11, 7, 0)),
            event("Standup", start: try date(2026, 12, 11, 10, 0), end: try date(2026, 12, 11, 10, 15)),
            event("Holiday", start: try date(2026, 12, 11, 0, 0), end: try date(2026, 12, 12, 0, 0), allDay: true)
        ]

        let line = try XCTUnwrap(MorningBriefBuilder.eventsLine(events, at: fire, calendar: calendar))
        XCTAssertTrue(line.hasPrefix("2 events. First: Standup at 10"), line)

        let nextDay = try date(2026, 12, 12, 7, 30)
        XCTAssertNil(MorningBriefBuilder.eventsLine(events, at: nextDay, calendar: calendar))
    }

    func testImportantMailOnlyRidesOnTheNextBrief() throws {
        let inputs = DailySummaryInputs(importantEmails: [
            mail("1", from: "Acme Recruiting"),
            mail("2", from: "Jane Doe"),
            mail("3", from: "Acme Recruiting")
        ])

        let plan = DailySummaryPlanner.plan(
            now: try date(2026, 12, 10, 15, 0),
            settings: DailySummarySettings(),
            inputs: inputs,
            calendar: calendar
        )

        XCTAssertTrue(plan[0].body.contains("3 important emails: Acme Recruiting, Jane Doe"), plan[0].body)
        XCTAssertFalse(plan[1].body.contains("important email"), plan[1].body)
    }

    func testTurningEveryLineOffLeavesAGentleNudge() throws {
        var settings = DailySummarySettings()
        settings.morning.includesTasks = false
        settings.morning.includesCalendar = false
        settings.morning.includesEmail = false

        let plan = DailySummaryPlanner.plan(
            now: try date(2026, 12, 10, 15, 0),
            settings: settings,
            inputs: DailySummaryInputs(tasks: [TaskItem(title: "Hidden", dueDate: try date(2026, 12, 11, 9, 0))]),
            calendar: calendar
        )

        XCTAssertEqual(plan.first?.body, "Open Orbit to plan your day.")
    }

    func testTurningTheBriefOffSchedulesNothing() throws {
        var settings = DailySummarySettings()
        settings.morning.isEnabled = false

        let plan = DailySummaryPlanner.plan(
            now: try date(2026, 12, 10, 15, 0),
            settings: settings,
            inputs: DailySummaryInputs(finance: overview([])),
            calendar: calendar
        )

        XCTAssertTrue(plan.allSatisfy { $0.kind != .morning })
    }

    // MARK: Spending

    func testWeeklySummaryCoversTheSevenDaysBeforeAndComparesWithTheWeekBefore() throws {
        // 14 Dec 2026 is a Monday, so the week is Mon 7 to Sun 13 Dec.
        let fire = try date(2026, 12, 14, 7, 30)
        let finance = overview([
            purchase("a", "Cafe", 50, on: "2026-12-08"),
            purchase("b", "Costco", 150, on: "2026-12-12"),
            purchase("c", "Pending", 20, on: "2026-12-13", pending: true),
            purchase("d", "Last week", 100, on: "2026-12-05"),
            purchase("e", "Fire day", 30, on: "2026-12-14"),
            transfer("f", 500, on: "2026-12-09"),
            purchase("g", "Older", 10, on: "2026-11-29")
        ])

        let item = SpendingSummaryBuilder.notification(
            kind: .weekly,
            firingAt: fire,
            overview: finance,
            dataAsOf: try date(2026, 12, 14, 6, 0),
            options: DailySummarySettings().weekly,
            showsAmounts: true,
            calendar: calendar
        )

        XCTAssertEqual(item.title, "Weekly spending")
        XCTAssertEqual(item.route, "orbit://finance")
        XCTAssertTrue(item.body.contains("$200 spent, $100 more than the week before."), item.body)
        XCTAssertTrue(item.body.contains("Biggest: Costco $150"), item.body)
        XCTAssertTrue(item.body.contains("Top: "), item.body)
    }

    func testDataThatEndsMidWeekSaysSoFarAndSkipsTheComparison() throws {
        let finance = overview([
            purchase("a", "Cafe", 50, on: "2026-12-08"),
            purchase("d", "Last week", 100, on: "2026-12-05"),
            purchase("g", "Older", 10, on: "2026-11-29")
        ])

        let item = SpendingSummaryBuilder.notification(
            kind: .weekly,
            firingAt: try date(2026, 12, 14, 7, 30),
            overview: finance,
            dataAsOf: try date(2026, 12, 11, 18, 0),
            options: DailySummarySettings().weekly,
            showsAmounts: true,
            calendar: calendar
        )

        XCTAssertTrue(item.body.contains("so far: $50.00 spent."), item.body)
        XCTAssertFalse(item.body.contains("the week before"), item.body)
    }

    func testHiddenAmountsKeepDollarsOffTheNotification() throws {
        let finance = overview([
            purchase("a", "Cafe", 200, on: "2026-12-08"),
            purchase("d", "Last week", 100, on: "2026-12-05"),
            purchase("g", "Older", 10, on: "2026-11-29")
        ])

        let item = SpendingSummaryBuilder.notification(
            kind: .weekly,
            firingAt: try date(2026, 12, 14, 7, 30),
            overview: finance,
            dataAsOf: try date(2026, 12, 14, 6, 0),
            options: DailySummarySettings().weekly,
            showsAmounts: false,
            calendar: calendar
        )

        XCTAssertFalse(item.body.contains("$"), item.body)
        XCTAssertTrue(item.body.contains("spending was up 100% on the week before."), item.body)
        XCTAssertTrue(item.body.contains("Biggest charge: Cafe"), item.body)
    }

    func testMonthlySummaryCoversThePreviousMonth() throws {
        let finance = overview([
            purchase("a", "Rent", 1_500, on: "2026-12-01"),
            purchase("b", "Groceries", 300, on: "2026-12-20"),
            purchase("c", "January", 99, on: "2027-01-01"),
            purchase("d", "November", 2_000, on: "2026-11-15"),
            purchase("e", "October", 10, on: "2026-10-31")
        ])

        let item = SpendingSummaryBuilder.notification(
            kind: .monthly,
            firingAt: try date(2027, 1, 1, 7, 30),
            overview: finance,
            dataAsOf: try date(2027, 1, 1, 5, 0),
            options: DailySummarySettings().monthly,
            showsAmounts: true,
            calendar: calendar
        )

        XCTAssertEqual(item.title, "December spending")
        XCTAssertTrue(item.body.contains("$1,800 spent, $200 less than November."), item.body)
    }

    func testNoDataForThePeriodAsksToOpenOrbit() throws {
        let item = SpendingSummaryBuilder.notification(
            kind: .weekly,
            firingAt: try date(2026, 12, 14, 7, 30),
            overview: overview([purchase("a", "Cafe", 50, on: "2026-11-02")]),
            dataAsOf: try date(2026, 11, 3, 9, 0),
            options: DailySummarySettings().weekly,
            showsAmounts: true,
            calendar: calendar
        )

        XCTAssertTrue(item.body.hasPrefix("Open Orbit to update your spending"), item.body)
    }

    func testSpendingSummariesNeedFinanceAndFollowTheirSettings() throws {
        let now = try date(2026, 12, 10, 15, 0)
        var settings = DailySummarySettings()
        settings.morning.isEnabled = false

        let withoutFinance = DailySummaryPlanner.plan(now: now, settings: settings, inputs: DailySummaryInputs(), calendar: calendar)
        XCTAssertTrue(withoutFinance.isEmpty)

        let withFinance = DailySummaryPlanner.plan(
            now: now,
            settings: settings,
            inputs: DailySummaryInputs(finance: overview([]), financeAsOf: now),
            calendar: calendar
        )
        let weekly = withFinance.filter { $0.kind == .weekly }
        let monthly = withFinance.filter { $0.kind == .monthly }
        XCTAssertEqual(weekly.first?.fireDate, try date(2026, 12, 14, 7, 30))
        XCTAssertEqual(monthly.first?.fireDate, try date(2027, 1, 1, 7, 30))
        XCTAssertEqual(weekly.count, DailySummaryPlanner.spendingOccurrencesAhead)

        settings.weekly.day = 1
        settings.weekly.minutes = 19 * 60
        let sunday = DailySummaryPlanner.plan(
            now: now,
            settings: settings,
            inputs: DailySummaryInputs(finance: overview([]), financeAsOf: now),
            calendar: calendar
        ).first { $0.kind == .weekly }
        XCTAssertEqual(sunday?.fireDate, try date(2026, 12, 13, 19, 0))
    }

    // MARK: Settings and clocks

    func testSettingsStartAtTheirDefaultsAndStayInRange() throws {
        let suite = "com.hetpatel.jobradar.tests.summaries.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        XCTAssertEqual(DailySummarySettings.load(from: defaults), DailySummarySettings())
        XCTAssertEqual(DailySummarySettings().morning.minutes, 7 * 60 + 30)
        XCTAssertEqual(DailySummarySettings().weekly.day, 2)

        defaults.set(9, forKey: DailySummarySettings.Key.weeklyWeekday)
        defaults.set(31, forKey: DailySummarySettings.Key.monthlyDay)
        defaults.set(-5, forKey: DailySummarySettings.Key.morningMinutes)
        defaults.set(false, forKey: DailySummarySettings.Key.morningEnabled)
        let loaded = DailySummarySettings.load(from: defaults)
        XCTAssertEqual(loaded.weekly.day, 7)
        XCTAssertEqual(loaded.monthly.day, 28)
        XCTAssertEqual(loaded.morning.minutes, 0)
        XCTAssertFalse(loaded.morning.isEnabled)
    }

    func testATimeSkippedByAClockChangeMovesPastTheGap() throws {
        // Chile skips from midnight to 1 AM on 6 Sep 2026.
        var santiago = Calendar(identifier: .gregorian)
        santiago.timeZone = try XCTUnwrap(TimeZone(identifier: "America/Santiago"))
        let now = try XCTUnwrap(santiago.date(from: DateComponents(year: 2026, month: 9, day: 5, hour: 22)))

        let next = try XCTUnwrap(DailySummaryPlanner.nextDates(
            matching: DailySummaryPlanner.timeComponents(30),
            after: now,
            count: 1,
            calendar: santiago
        ).first)

        XCTAssertEqual(santiago.component(.day, from: next), 6)
        XCTAssertGreaterThanOrEqual(santiago.component(.hour, from: next), 1)
    }

    // MARK: Fixtures

    private func date(_ year: Int, _ month: Int, _ day: Int, _ hour: Int, _ minute: Int) throws -> Date {
        try XCTUnwrap(calendar.date(from: DateComponents(
            year: year, month: month, day: day, hour: hour, minute: minute
        )))
    }

    private func event(_ title: String, start: Date, end: Date, allDay: Bool = false) -> UnifiedCalendarEvent {
        UnifiedCalendarEvent(
            id: title,
            provider: .apple,
            calendarID: "cal",
            title: title,
            start: start,
            end: end,
            location: nil,
            notes: nil,
            meetingURL: nil,
            isAllDay: allDay,
            relatedJobApplicationID: nil
        )
    }

    private func mail(_ id: String, from sender: String) -> InboxMessage {
        InboxMessage(
            id: id,
            provider: .gmail,
            accountID: "gmail:me",
            accountEmail: "me@example.com",
            senderName: sender,
            senderEmail: "\(id)@example.com",
            subject: "Hello",
            aiSummary: "",
            receivedAt: .now,
            importance: .high,
            actionRequired: true,
            section: .needsAction
        )
    }

    private func overview(_ transactions: [FinanceTransaction]) -> FinanceOverview {
        FinanceOverview(
            institutions: [],
            accounts: [],
            recentTransactions: transactions,
            monthlyInflow: 0,
            monthlyOutflow: 0,
            totalCash: 0,
            totalCreditBalance: 0,
            totalInvestments: 0,
            recurringPayments: nil,
            monthlyRecurringTotal: nil,
            spendingByCategory: nil,
            currencyCode: "USD",
            lastUpdatedAt: nil
        )
    }

    private func purchase(
        _ id: String,
        _ merchant: String,
        _ amount: Double,
        on day: String,
        pending: Bool = false
    ) -> FinanceTransaction {
        FinanceTransaction(
            id: id,
            accountID: "card",
            date: day,
            name: merchant,
            merchantName: merchant,
            category: "Food and Drink",
            amount: amount,
            direction: .outflow,
            nature: .purchase,
            pending: pending,
            currencyCode: "USD"
        )
    }

    private func transfer(_ id: String, _ amount: Double, on day: String) -> FinanceTransaction {
        FinanceTransaction(
            id: id,
            accountID: "checking",
            date: day,
            name: "Transfer to savings",
            merchantName: nil,
            category: "Transfer",
            amount: amount,
            direction: .outflow,
            nature: .accountTransfer,
            pending: false,
            currencyCode: "USD"
        )
    }
}

final class MorningWeatherTests: XCTestCase {
    private var calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/New_York")!
        calendar.locale = Locale(identifier: "en_US")
        return calendar
    }()

    func testWeatherLineFollowsThePhonesTemperatureUnit() throws {
        let brief = try date(2026, 12, 11, 7, 30)
        let day = try forecast(for: brief, fetchedAt: try date(2026, 12, 10, 20, 0))

        XCTAssertEqual(
            MorningBriefBuilder.weatherLine(day, at: brief, calendar: calendar, locale: Locale(identifier: "en_US")),
            "Mostly cloudy, high 54°, low 39°."
        )
        XCTAssertEqual(
            MorningBriefBuilder.weatherLine(day, at: brief, calendar: calendar, locale: Locale(identifier: "en_GB")),
            "Mostly cloudy, high 12°, low 4°."
        )
        XCTAssertEqual(MorningBriefBuilder.temperature(-0.3, locale: Locale(identifier: "en_GB")), "0°")
    }

    func testWeatherLineSaysWhenRainIsLikelyToStart() throws {
        let brief = try date(2026, 12, 11, 7, 30)
        var day = try forecast(for: brief, fetchedAt: try date(2026, 12, 11, 6, 30))
        day.condition = "Rain"
        day.precipitationChance = 0.7
        day.precipitation = "rain"
        day.hours = [
            .init(date: try date(2026, 12, 11, 7, 0), precipitationChance: 0.1),
            .init(date: try date(2026, 12, 11, 16, 0), precipitationChance: 0.8),
            .init(date: try date(2026, 12, 11, 15, 0), precipitationChance: 0.6)
        ]

        let line = MorningBriefBuilder.weatherLine(day, at: brief, calendar: calendar, locale: Locale(identifier: "en_US"))

        XCTAssertTrue(line.hasPrefix("Rain, high 54°, low 39°. 70% chance of rain around "), line)
        XCTAssertTrue(line.contains("3:00"), line)
    }

    func testRainAlreadyLikelyWhenTheBriefArrivesHasNoStartTime() throws {
        let brief = try date(2026, 12, 11, 7, 30)
        var day = try forecast(for: brief, fetchedAt: try date(2026, 12, 11, 6, 30))
        day.precipitationChance = 0.8
        day.precipitation = "snow"
        day.hours = [.init(date: try date(2026, 12, 11, 7, 0), precipitationChance: 0.9)]

        XCTAssertEqual(
            MorningBriefBuilder.weatherLine(day, at: brief, calendar: calendar, locale: Locale(identifier: "en_US")),
            "Mostly cloudy, high 54°, low 39°. 80% chance of snow."
        )
    }

    func testOnlyAForecastFetchedWithinADayReachesTheBrief() throws {
        let now = try date(2026, 12, 10, 15, 24)
        let tomorrow = try date(2026, 12, 11, 7, 30)
        let dayAfter = try date(2026, 12, 12, 7, 30)
        let inputs = DailySummaryInputs(forecasts: [
            try forecast(for: tomorrow, fetchedAt: now),
            try forecast(for: dayAfter, fetchedAt: now)
        ])

        let plan = DailySummaryPlanner.plan(now: now, settings: DailySummarySettings(), inputs: inputs, calendar: calendar)

        XCTAssertTrue(plan[0].body.hasPrefix("Mostly cloudy, high "), plan[0].body)
        XCTAssertTrue(plan[0].body.contains("No To Dos due today."))
        XCTAssertFalse(plan[1].body.contains("Mostly cloudy"), "Fetched 40 hours ahead is too old")

        var settings = DailySummarySettings()
        settings.morning.includesWeather = false
        let withoutWeather = DailySummaryPlanner.plan(now: now, settings: settings, inputs: inputs, calendar: calendar)
        XCTAssertFalse(withoutWeather[0].body.contains("Mostly cloudy"))
    }

    func testForecastDaysEndWhereTheNextDayStarts() throws {
        // Clocks go forward on March 8, 2026, so that day has 23 hours.
        let first = try date(2026, 3, 8, 0, 0)
        let second = try date(2026, 3, 9, 0, 0)
        XCTAssertEqual(second.timeIntervalSince(first), 23 * 3600)
        let days = [second, first].map {
            MorningWeatherService.Day(
                start: $0, condition: "Clear", high: 10, low: 0,
                precipitationChance: 0, precipitation: nil
            )
        }
        let hours = [
            MorningForecast.Hour(date: try date(2026, 3, 8, 23, 0), precipitationChance: 0.2),
            MorningForecast.Hour(date: try date(2026, 3, 9, 0, 0), precipitationChance: 0.4)
        ]
        let location = MorningWeatherService.SavedLocation(latitude: 40.71, longitude: -74.01, savedAt: first)

        let result = MorningWeatherService.forecasts(days: days, hours: hours, location: location, fetchedAt: first)

        XCTAssertEqual(result.map(\.start), [first, second])
        XCTAssertEqual(result[0].end, second)
        XCTAssertEqual(result[1].end, second.addingTimeInterval(86_400))
        XCTAssertEqual(result[0].hours.map(\.precipitationChance), [0.2])
        XCTAssertEqual(result[1].hours.map(\.precipitationChance), [0.4])
        XCTAssertTrue(result[0].covers(try date(2026, 3, 8, 7, 30)))
    }

    func testWeatherIsOnByDefaultAndCanBeTurnedOff() throws {
        let suite = "MorningWeatherTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        XCTAssertTrue(DailySummarySettings.load(from: defaults).morning.includesWeather)
        defaults.set(false, forKey: DailySummarySettings.Key.morningWeather)
        XCTAssertFalse(DailySummarySettings.load(from: defaults).morning.includesWeather)
    }

    // MARK: Helpers

    private func forecast(for brief: Date, fetchedAt: Date) throws -> MorningForecast {
        let start = calendar.startOfDay(for: brief)
        let end = try XCTUnwrap(calendar.date(byAdding: .day, value: 1, to: start))
        return MorningForecast(
            start: start,
            end: end,
            condition: "Mostly Cloudy",
            highCelsius: 12.2,
            lowCelsius: 3.9,
            precipitationChance: 0.1,
            precipitation: nil,
            hours: [],
            latitude: 40.71,
            longitude: -74.01,
            fetchedAt: fetchedAt
        )
    }

    private func date(_ year: Int, _ month: Int, _ day: Int, _ hour: Int, _ minute: Int) throws -> Date {
        try XCTUnwrap(calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute)))
    }
}

final class ImportantAlertsTests: XCTestCase {
    private var calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/New_York")!
        calendar.locale = Locale(identifier: "en_US")
        return calendar
    }()

    func testEventShowsFromAnHourBeforeUntilTenMinutesAfterItStarts() throws {
        let snapshot = ImportantAlertsSnapshot(events: [.init(id: "1", title: "Standup", start: try date(2026, 12, 10, 10, 0))])

        XCTAssertTrue(alerts(at: try date(2026, 12, 10, 8, 59), snapshot: snapshot).isEmpty)
        let before = alerts(at: try date(2026, 12, 10, 9, 0), snapshot: snapshot)
        XCTAssertEqual(before.map(\.title), ["Standup"])
        XCTAssertEqual(before.first?.kind, .event)
        XCTAssertTrue(before.first?.detail?.contains("10:00") == true)
        XCTAssertEqual(alerts(at: try date(2026, 12, 10, 10, 5), snapshot: snapshot).first?.detail, "Now")
        XCTAssertTrue(alerts(at: try date(2026, 12, 10, 10, 10), snapshot: snapshot).isEmpty)
    }

    func testOverdueToDosComeFirstThenThoseDueWithinTwoHours() throws {
        let now = try date(2026, 12, 10, 13, 0)
        let tasks = [
            TaskItem(title: "Pay rent", dueDate: try date(2026, 12, 8, 9, 0)),
            TaskItem(title: "Call bank", dueDate: try date(2026, 12, 9, 0, 0)),
            TaskItem(title: "Missed call", dueDate: try date(2026, 12, 10, 12, 0)),
            TaskItem(title: "Send deck", dueDate: try date(2026, 12, 10, 14, 30)),
            TaskItem(title: "Later today", dueDate: try date(2026, 12, 10, 18, 0)),
            TaskItem(title: "Sometime today", dueDate: try date(2026, 12, 10, 0, 0)),
            TaskItem(title: "Done", dueDate: try date(2026, 12, 7, 9, 0), isCompleted: true)
        ]

        let result = ImportantAlerts.make(at: now, tasks: tasks, snapshot: ImportantAlertsSnapshot(), calendar: calendar)

        XCTAssertEqual(result.map(\.kind), [.overdueTasks, .taskDueSoon])
        XCTAssertEqual(result[0].title, "3 overdue To Dos")
        XCTAssertEqual(result[0].detail, "Pay rent")
        XCTAssertEqual(result[0].route, "orbit://tasks")
        XCTAssertEqual(result[1].title, "Send deck")
        XCTAssertTrue(result[1].detail?.hasPrefix("Due ") == true)
        XCTAssertTrue(result[1].titleIsPrivate)
    }

    func testCardPaymentsShowFromThreeDaysBeforeTheyAreDue() throws {
        let now = try date(2026, 12, 10, 8, 0) // A Thursday.
        var snapshot = ImportantAlertsSnapshot(cardPayments: [
            .init(id: "amex", name: "Amex Gold", dueDay: "2026-12-11", minimumPayment: 35, currencyCode: "USD"),
            .init(id: "visa", name: "Visa", dueDay: "2026-12-13", minimumPayment: nil, currencyCode: "USD"),
            .init(id: "far", name: "Far", dueDay: "2026-12-14", minimumPayment: 20, currencyCode: "USD"),
            .init(id: "past", name: "Past", dueDay: "2026-12-09", minimumPayment: 20, currencyCode: "USD")
        ])

        var result = alerts(at: now, snapshot: snapshot)
        XCTAssertEqual(result.map(\.title), ["Amex Gold", "Visa"])
        XCTAssertEqual(result[0].detail, "Payment due tomorrow · Min $35.00")
        XCTAssertEqual(result[1].detail, "Payment due Sunday")
        XCTAssertEqual(result[0].rank, 3)
        XCTAssertEqual(result[1].rank, 5)

        snapshot.showsAmounts = false
        result = alerts(at: now, snapshot: snapshot)
        XCTAssertEqual(result[0].detail, "Payment due tomorrow")
    }

    func testImportantEmailsAreOneAlertThatAgesOutAfterADayAndAHalf() throws {
        let now = try date(2026, 12, 10, 12, 0)
        let snapshot = ImportantAlertsSnapshot(emails: [
            .init(id: "1", sender: "Maya", receivedAt: try date(2026, 12, 9, 1, 0)),
            .init(id: "2", sender: "Chase", receivedAt: try date(2026, 12, 10, 9, 0)),
            .init(id: "3", sender: "Maya", receivedAt: try date(2026, 12, 10, 10, 0)),
            .init(id: "4", sender: "Landlord", receivedAt: try date(2026, 12, 10, 11, 0))
        ])

        let result = alerts(at: now, snapshot: snapshot)
        XCTAssertEqual(result.count, 1)
        XCTAssertEqual(result[0].title, "4 important emails")
        XCTAssertEqual(result[0].detail, "From Maya, Chase +1")
        XCTAssertEqual(result[0].route, "orbit://inbox")

        // 36 hours after the first one arrived.
        XCTAssertEqual(alerts(at: try date(2026, 12, 10, 13, 0), snapshot: snapshot).first?.title, "3 important emails")
    }

    func testEditWidgetChoicesHideKinds() throws {
        let now = try date(2026, 12, 10, 9, 30)
        let snapshot = ImportantAlertsSnapshot(
            events: [.init(id: "1", title: "Standup", start: try date(2026, 12, 10, 10, 0))],
            emails: [.init(id: "1", sender: "Maya", receivedAt: now)]
        )
        var options = ImportantAlertOptions()
        options.calendar = false

        let result = ImportantAlerts.make(at: now, tasks: [], snapshot: snapshot, options: options, calendar: calendar)

        XCTAssertEqual(result.map(\.kind), [.emails])
    }

    func testTimelineHasAnEntryForEveryChange() throws {
        let now = try date(2026, 12, 10, 8, 0)
        let snapshot = ImportantAlertsSnapshot(events: [.init(id: "1", title: "Standup", start: try date(2026, 12, 10, 10, 0))])
        let tasks = [TaskItem(title: "Send deck", dueDate: try date(2026, 12, 10, 15, 0))]

        let dates = ImportantAlerts.changeDates(from: now, tasks: tasks, snapshot: snapshot, calendar: calendar)

        XCTAssertEqual(dates.first, now)
        XCTAssertEqual(dates, dates.sorted())
        for expected in [
            try date(2026, 12, 10, 9, 0), try date(2026, 12, 10, 10, 0), try date(2026, 12, 10, 10, 10),
            try date(2026, 12, 10, 13, 0), try date(2026, 12, 10, 15, 0), try date(2026, 12, 11, 0, 0)
        ] {
            XCTAssertTrue(dates.contains(expected), "Missing \(expected)")
        }
        XCTAssertTrue(dates.allSatisfy { $0 <= now.addingTimeInterval(24 * 60 * 60) })
        XCTAssertLessThanOrEqual(dates.count, ImportantAlerts.maximumEntries)
    }

    func testAppSharesOnlyItemsThatCanBecomeAlerts() throws {
        let now = try date(2026, 12, 10, 8, 0)
        var inputs = DailySummaryInputs()
        inputs.events = [
            event("Soon", start: try date(2026, 12, 10, 9, 0)),
            event("Holiday", start: try date(2026, 12, 10, 0, 0), allDay: true),
            event("Over", start: try date(2026, 12, 10, 7, 0)),
            event("Next week", start: try date(2026, 12, 17, 9, 0))
        ]
        inputs.finance = overview(accounts: [
            account("amex", kind: .creditCard, balance: 420, liability: FinanceLiability(
                minimumPayment: 35, lastStatementBalance: 420, nextPaymentDueDate: "2026-12-11"
            )),
            account("paid", kind: .creditCard, balance: 0, liability: FinanceLiability(
                minimumPayment: 0, lastStatementBalance: 0, nextPaymentDueDate: "2026-12-11"
            )),
            account("checking", kind: .checking, balance: 900, liability: nil)
        ])

        let snapshot = ImportantAlertsSnapshot(inputs: inputs, showsAmounts: true, now: now)

        XCTAssertEqual(snapshot.events.map(\.title), ["Soon"])
        XCTAssertEqual(snapshot.cardPayments.map(\.id), ["amex"])
        XCTAssertEqual(snapshot.cardPayments.first?.dueDay, "2026-12-11")
        XCTAssertTrue(snapshot.emails.isEmpty)
    }

    func testStoreWritesOnlyWhenSomethingChanged() throws {
        let suite = "ImportantAlertsTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let snapshot = ImportantAlertsSnapshot(emails: [.init(id: "1", sender: "Maya", receivedAt: try date(2026, 12, 10, 9, 0))])

        XCTAssertTrue(ImportantAlertsStore.update(snapshot, in: defaults, reloadsWidget: false))
        XCTAssertFalse(ImportantAlertsStore.update(snapshot, in: defaults, reloadsWidget: false))
        XCTAssertEqual(ImportantAlertsStore.load(from: defaults), snapshot)
        XCTAssertTrue(ImportantAlertsStore.update(ImportantAlertsSnapshot(), in: defaults, reloadsWidget: false))
    }

    // MARK: Helpers

    private func alerts(at date: Date, snapshot: ImportantAlertsSnapshot) -> [ImportantAlert] {
        ImportantAlerts.make(at: date, tasks: [], snapshot: snapshot, calendar: calendar)
    }

    private func date(_ year: Int, _ month: Int, _ day: Int, _ hour: Int, _ minute: Int) throws -> Date {
        try XCTUnwrap(calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute)))
    }

    private func event(_ title: String, start: Date, allDay: Bool = false) -> UnifiedCalendarEvent {
        UnifiedCalendarEvent(
            id: title,
            provider: .apple,
            calendarID: "cal",
            title: title,
            start: start,
            end: start.addingTimeInterval(1800),
            location: nil,
            notes: nil,
            meetingURL: nil,
            isAllDay: allDay,
            relatedJobApplicationID: nil
        )
    }

    private func account(_ id: String, kind: FinanceAccountKind, balance: Double, liability: FinanceLiability?) -> FinanceAccount {
        FinanceAccount(
            id: id,
            itemID: "item",
            institutionName: "Bank",
            name: id,
            officialName: nil,
            mask: nil,
            kind: kind,
            subtype: nil,
            currentBalance: balance,
            availableBalance: nil,
            currencyCode: "USD",
            liability: liability
        )
    }

    private func overview(accounts: [FinanceAccount]) -> FinanceOverview {
        FinanceOverview(
            institutions: [],
            accounts: accounts,
            recentTransactions: [],
            monthlyInflow: 0,
            monthlyOutflow: 0,
            totalCash: 0,
            totalCreditBalance: 0,
            totalInvestments: 0,
            recurringPayments: nil,
            monthlyRecurringTotal: nil,
            spendingByCategory: nil,
            currencyCode: "USD",
            lastUpdatedAt: nil
        )
    }
}
