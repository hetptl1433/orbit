import Foundation

/// Builds the Apple Watch briefing from what the iPhone already has loaded.
/// It never fetches: it's called after refreshes and when the Watch asks.
extension AppState {
    func publishWatchBriefing(now: Date = .now) {
        WatchTaskSyncService.shared.publish(briefing: makeWatchBriefing(now: now))
    }

    func makeWatchBriefing(now: Date = .now, calendar: Calendar = .current) -> WatchBriefing {
        WatchBriefing(
            generatedAt: now,
            events: watchEvents(now: now, calendar: calendar),
            inbox: watchInbox(now: now),
            jobs: watchJobs(now: now, calendar: calendar),
            money: watchMoney(),
            health: watchHealth()
        )
    }

    /// What's left of today and all of tomorrow.
    private func watchEvents(now: Date, calendar: Calendar) -> [WatchBriefing.Event]? {
        guard connections.calendarConnected else { return nil }
        let startOfToday = calendar.startOfDay(for: now)
        let horizon = calendar.date(byAdding: .day, value: 2, to: startOfToday) ?? now
        return (calendarState.value ?? [])
            .filter { event in
                let end = event.end ?? event.start.addingTimeInterval(event.isAllDay ? 86_400 : 3_600)
                return end > now && event.start < horizon
            }
            .sorted { $0.start < $1.start }
            .prefix(10)
            .map { event in
                WatchBriefing.Event(
                    id: event.id,
                    title: Self.clipped(event.title, to: 80),
                    start: event.start,
                    end: event.end,
                    location: event.location.map { Self.clipped($0, to: 60) },
                    isAllDay: event.isAllDay,
                    isImportant: event.isImportant || event.relatedJobApplicationID != nil
                )
            }
    }

    /// The Watch shows the same important mail the iPhone Inbox leads with.
    private func watchInbox(now: Date) -> WatchBriefing.Inbox? {
        guard connections.emailConnected else { return nil }
        let messages = inbox.state.value ?? []
        let relevant = messages
            .filter { $0.section != .everythingElse || $0.isActionPending(now: now) }
            .sorted { lhs, rhs in
                let lhsAction = lhs.isActionPending(now: now)
                let rhsAction = rhs.isActionPending(now: now)
                if lhsAction != rhsAction { return lhsAction }
                if lhs.importance != rhs.importance { return lhs.importance > rhs.importance }
                return lhs.receivedAt > rhs.receivedAt
            }
        return WatchBriefing.Inbox(
            needsActionCount: messages.filter { $0.isActionPending(now: now) }.count,
            unreadCount: relevant.filter { !$0.isRead }.count,
            messages: relevant.prefix(8).map { message in
                WatchBriefing.Message(
                    id: message.id,
                    sender: Self.clipped(message.sender, to: 50),
                    subject: Self.clipped(message.subject, to: 90),
                    summary: Self.clipped(message.aiSummary, to: 240),
                    receivedAt: message.receivedAt,
                    needsAction: message.isActionPending(now: now),
                    isRead: message.isRead
                )
            }
        )
    }

    /// Active applications, soonest interview or follow-up first.
    private func watchJobs(now: Date, calendar: Calendar) -> WatchBriefing.Jobs {
        let startOfToday = calendar.startOfDay(for: now)
        let active = jobs.allApplications().filter { $0.status.isActive }
        let highlights = active.map { job -> WatchBriefing.Job in
            let interview = (job.interviewDates + [job.interviewDate].compactMap { $0 })
                .filter { $0 >= startOfToday }
                .min()
            let followUp = job.followUpDate.flatMap { $0 >= startOfToday ? $0 : nil }
            let next: Date?
            let isInterview: Bool
            switch (interview, followUp) {
            case let (interview?, followUp?):
                next = min(interview, followUp)
                isInterview = interview <= followUp
            case let (interview?, nil):
                next = interview
                isInterview = true
            case let (nil, followUp?):
                next = followUp
                isInterview = false
            case (nil, nil):
                next = nil
                isInterview = false
            }
            return WatchBriefing.Job(
                id: job.id,
                company: Self.clipped(job.company, to: 50),
                role: Self.clipped(job.position, to: 70),
                status: job.status.rawValue,
                nextAction: Self.clipped(job.nextAction, to: 120),
                nextDate: next,
                nextDateIsInterview: isInterview
            )
        }
        // `allApplications()` is newest-first, and the sort is stable, so
        // undated jobs stay in that order after the dated ones.
        .enumerated()
        .sorted { lhs, rhs in
            switch (lhs.element.nextDate, rhs.element.nextDate) {
            case let (l?, r?): return l == r ? lhs.offset < rhs.offset : l < r
            case (.some, nil): return true
            case (nil, .some): return false
            case (nil, nil): return lhs.offset < rhs.offset
            }
        }
        .map(\.element)

        return WatchBriefing.Jobs(
            activeCount: active.count,
            interviewingCount: active.filter { [.interview, .finalInterview].contains($0.status) }.count,
            offerCount: active.filter { $0.status.isOffer }.count,
            highlights: Array(highlights.prefix(8))
        )
    }

    private func watchMoney() -> WatchBriefing.Money? {
        guard let overview = finance.state.value else { return nil }
        let recent = overview.recentTransactions
            .map { ($0, Self.transactionDay.date(from: $0.date)) }
            .sorted { ($0.1 ?? .distantPast) > ($1.1 ?? .distantPast) }
            .prefix(8)
            .map { transaction, date in
                WatchBriefing.Transaction(
                    id: transaction.id,
                    name: Self.clipped(transaction.merchantName ?? transaction.name, to: 50),
                    amount: transaction.amount,
                    isInflow: transaction.direction == .inflow,
                    date: date,
                    pending: transaction.pending
                )
            }
        return WatchBriefing.Money(
            currencyCode: overview.currencyCode,
            cash: overview.totalCash,
            credit: overview.totalCreditBalance,
            monthInflow: overview.adjustedMonthlyInflow,
            monthOutflow: overview.adjustedMonthlyOutflow,
            recent: Array(recent)
        )
    }

    private func watchHealth() -> WatchBriefing.Health? {
        guard connections.healthConnected, let summary = health.state.value else { return nil }
        return WatchBriefing.Health(
            steps: summary.steps,
            moveKilocalories: summary.activeEnergyKilocalories,
            moveGoal: summary.moveGoalKilocalories,
            exerciseMinutes: summary.exerciseMinutes,
            exerciseGoal: summary.exerciseGoalMinutes,
            standHours: summary.standHours,
            standGoal: summary.standGoalHours,
            restingHeartRate: summary.restingHeartRate,
            sleepDuration: summary.sleepDuration,
            updatedAt: summary.updatedAt
        )
    }

    /// Keeps the application context well under WatchConnectivity's size limit.
    private static func clipped(_ text: String, to length: Int) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count > length else { return trimmed }
        return String(trimmed.prefix(length - 1)) + "…"
    }

    /// Finance providers send transaction days as `yyyy-MM-dd`.
    private static let transactionDay: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }()
}
