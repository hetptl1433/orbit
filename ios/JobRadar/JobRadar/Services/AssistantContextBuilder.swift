import Foundation

/// Builds the same privacy-filtered Orbit snapshot for typed chat, iPhone live
/// voice, and the paired Watch. Finance and derived Health details are included
/// only after the user explicitly enables each assistant-sharing preference.
@MainActor
struct AssistantContextBuilder {
    let app: AppState
    let inbox: EmailRepository
    let jobs: [JobApplication]
    let shareFinance: Bool
    let shareHealth: Bool

    init(
        app: AppState,
        inbox: EmailRepository,
        jobs: [JobApplication],
        shareFinance: Bool,
        shareHealth: Bool = false
    ) {
        self.app = app
        self.inbox = inbox
        self.jobs = jobs
        self.shareFinance = shareFinance
        self.shareHealth = shareHealth
    }

    /// A full session snapshot. The probe opts into Finance and Health branches,
    /// but the builder still omits either category unless its sharing preference
    /// is enabled.
    func liveContext() -> AssistantContext {
        var snapshot = context(
            for: "finance money account balance transaction income paycheck salary health sleep stress body load heart HRV respiratory workout steps mindfulness"
        )
        snapshot.memoryLines = app.assistantMemory.approvedForLiveSession().map {
            "- [\($0.category.rawValue)] \($0.text)"
        }
        return snapshot
    }

    func context(for prompt: String, financeOnly: Bool = false) -> AssistantContext {
        var lines: [String] = []
        let lowerPrompt = prompt.lowercased()
        lines.append("Connections: Gmail \(app.connections.gmailConnected ? "connected" : "not connected"), Outlook \(app.connections.outlookConnected ? "connected" : "not connected"), Calendar \(app.calendar.connectedProviders.map(\.label).sorted().joined(separator: ", ")), Health \(app.connections.healthConnected ? "connected" : "not connected").")

        let asksAboutFinance = AssistantFinanceIntent.matches(prompt)
        let asksAboutIncome = AssistantFinanceIntent.income(prompt)
        if asksAboutFinance {
            if !shareFinance {
                lines.append("Finance access is OFF. The owner can enable Allow Finance summary in Assistant in Finance or the chat menu.")
            } else {
                switch app.finance.state {
                case .loaded: break
                case .idle, .loading: lines.append("Finance data is not loaded yet; amounts are unavailable.")
                case .empty, .disconnected: lines.append("No connected Finance accounts are available.")
                case .failed: lines.append("Finance could not be loaded; amounts are unavailable.")
                }
            }
        }

        if shareFinance, case let .loaded(finance) = app.finance.state {
            let code = finance.currencyCode
            lines.append("User-approved Finance summary (currency \(code)):")
            lines.append("- Cash: \(finance.totalCash) \(code); credit-card balance: \(finance.totalCreditBalance) \(code); investments: \(finance.totalInvestments) \(code).")
            lines.append("- Current month inflow: \(finance.adjustedMonthlyInflow) \(code); spending: \(finance.adjustedMonthlyOutflow) \(code); net cash flow: \(finance.monthlyNetFlow) \(code).")
            lines.append("- Inflow is not necessarily income. Spending excludes card payments and transfers.")
            lines.append("- Snapshot updated: \(finance.lastUpdatedAt ?? "unknown").")
            if app.finance.refreshError != nil { lines.append("- Showing saved Finance data; latest refresh failed.") }

            if asksAboutFinance {
                let spending = FinanceSpendingAnalysis.make(overview: finance, period: .thisMonth)
                lines.append("Current-month spending by category (computed by Orbit from available records, \(code)):")
                for category in spending.categories.prefix(12) {
                    lines.append("- \(category.name): \(category.amount) \(code).")
                }
                if spending.categories.count > 12 {
                    lines.append("- \(spending.categories.count - 12) additional categories not shown.")
                }
                if let largest = spending.largestTransaction {
                    lines.append("- Largest recorded purchase: \(largest.displayName), \(largest.amount) \(code), \(largest.date).")
                }
                lines.append("Accounts:")
            }

            if asksAboutFinance {
                for account in finance.accounts.prefix(20) {
                    lines.append("- account: \(account.maskedName); institution=\(account.institutionName); type=\(account.kind.label); balance=\(account.currentBalance) \(account.currencyCode)")
                }
                if finance.accounts.count > 20 { lines.append("- \(finance.accounts.count - 20) additional accounts not shown.") }
            }

            if asksAboutFinance, !asksAboutIncome, !finance.recentTransactions.isEmpty {
                lines.append("Accounting rule: count only nature=purchase as spending. Credit-card payments and account transfers stay visible as activity but must never be added to spending or income.")
                lines.append("Recent normalized transactions:")
                for transaction in finance.recentTransactions.sorted(by: { $0.date > $1.date }).prefix(financeOnly ? 40 : 15) {
                    lines.append("- \(transaction.date); \(transaction.displayName); \(transaction.direction.rawValue)=\(transaction.amount) \(transaction.currencyCode); category=\(transaction.displayCategory); nature=\(transaction.resolvedNature.rawValue); pending=\(transaction.pending)")
                }
                let limit = financeOnly ? 40 : 15
                if finance.recentTransactions.count > limit {
                    lines.append("- \(finance.recentTransactions.count - limit) additional transactions not shown. Do not use this sample for totals.")
                }
            }

            if asksAboutIncome, case let .loaded(income) = app.finance.incomeState {
                lines.append("DETERMINISTIC INCOME TOOL RESULT (do not recompute or relabel inflow as income):")
                for summary in income.summaries {
                    lines.append("- \(summary.currencyCode) \(summary.amountBasis.rawValue): confirmed posted this month=\(summary.thisMonth.confirmed); pending=\(summary.thisMonth.pending); needs review excluded=\(summary.thisMonth.needsReview).")
                    lines.append("- \(summary.currencyCode): confirmed last month=\(summary.lastMonth.confirmed); confirmed YTD=\(summary.yearToDate); average monthly=\(summary.averageMonthly).")
                    lines.append("- \(summary.currencyCode): estimated annual=\(summary.estimatedAnnual.map { String(describing: $0) } ?? "unavailable"); month change=\(summary.changeAmount.map { String(describing: $0) } ?? "undefined"); change percent=\(summary.changePercent.map { String(describing: $0) } ?? "undefined").")
                    for source in summary.sources.prefix(20) {
                        lines.append("- income source: \(source.name); type=\(source.type.rawValue); frequency=\(source.frequency.rawValue); this month=\(source.thisMonth); YTD=\(source.yearToDate); average deposit=\(source.averagePayment); next expected=\(source.nextExpectedPaymentDate ?? "unavailable"); user confirmed=\(source.userConfirmed)")
                    }
                    if !summary.history.isEmpty {
                        lines.append("- confirmed income history: " + summary.history.map { "\($0.month)=\($0.confirmed)" }.joined(separator: "; "))
                    }
                    for transaction in summary.confirmedTransactions.prefix(10) {
                        lines.append("- confirmed observed net deposit: \(transaction.date); \(transaction.sourceName ?? transaction.merchantName ?? transaction.name); amount=\(transaction.amount) \(transaction.currencyCode); pending=\(transaction.pending)")
                    }
                    for paycheck in summary.expectedPaychecks.prefix(8) {
                        lines.append("- expected (not guaranteed): \(paycheck.sourceName); date=\(paycheck.date); estimated amount=\(paycheck.estimatedAmount) \(summary.currencyCode)")
                    }
                }
            } else if asksAboutIncome {
                lines.append("Confirmed income data is unavailable; do not substitute inflow for income.")
            }
        }

        if financeOnly {
            return AssistantContext(userName: app.user?.firstName ?? "the user", lines: lines)
        }

        if !app.tasks.prioritizedOpen.isEmpty {
            lines.append("Open To Do items (dated items are linked to Apple Calendar when enabled):")
            for task in app.tasks.prioritizedOpen.prefix(25) {
                let due = task.dueDate.map { "; due \($0.formatted(date: .abbreviated, time: .shortened))" } ?? ""
                lines.append("- id=\(task.id.uuidString); \(task.title); priority=\(task.priority.rawValue); source=\(task.source.rawValue)\(due)")
            }
        }

        if !app.tasks.suggestions.isEmpty {
            lines.append("Unreviewed To Do suggestions extracted from email:")
            for task in app.tasks.suggestions.prefix(15) {
                lines.append("- \(task.title)")
            }
        }

        let recentCompleted = app.tasks.completed.prefix(10)
        if !recentCompleted.isEmpty {
            lines.append("Recently completed To Dos:")
            for task in recentCompleted {
                lines.append("- \(task.title); completed or updated \(task.updatedAt.formatted(date: .abbreviated, time: .shortened))")
            }
        }

        if !app.detectedJobUpdates.isEmpty {
            lines.append("Unreviewed job updates detected from connected email:")
            for update in app.detectedJobUpdates.prefix(15) {
                let role = update.role.isEmpty ? "" : " — \(update.role)"
                let next = update.nextAction.isEmpty ? "" : "; next: \(update.nextAction)"
                lines.append("- \(update.company)\(role) [\(update.status.rawValue)]\(next); evidence: \(update.reason)")
            }
        }

        if !jobs.isEmpty {
            lines.append("Job applications (\(jobs.count) total):")
            for job in jobs.prefix(25) {
                let role = job.position.isEmpty ? "?" : job.position
                let next = job.nextAction.isEmpty ? "" : "; next: \(job.nextAction)"
                lines.append("- \(job.company) — \(role) [\(job.status.rawValue)]\(next)")
            }
        }

        if case let .loaded(messages) = inbox.state, !messages.isEmpty {
            lines.append("Recent important emails:")
            for message in messages.prefix(10) {
                lines.append("- [\(message.provider.label); \(message.mailboxEmail)] \(message.sender): \(message.subject) — \(message.aiSummary)\(message.actionRequired ? " [action required]" : "")")
            }
        }

        let events = app.calendar.events
        if !events.isEmpty {
            lines.append("Upcoming unified calendar events:")
            for event in events.prefix(20) {
                lines.append("- [\(event.provider.label)] \(event.start.formatted(date: .abbreviated, time: .shortened)): \(event.title)")
            }
        }

        let asksAboutHealth = [
            "health", "sleep", "stress", "body load", "hrv", "heart", "cardio",
            "oxygen", "respiratory", "breathing", "workout", "exercise", "steps",
            "walking", "mindful", "weight", "body fat", "bmi", "temperature",
            "recovery", "readiness"
        ].contains { lowerPrompt.contains($0) }
        if shareHealth, asksAboutHealth, case let .loaded(summary) = app.health.state {
            appendHealthContext(summary, to: &lines)
        }

        let enabledAutomations = app.automations.automations.filter(\.enabled)
        if !enabledAutomations.isEmpty {
            lines.append("Enabled Orbit automations:")
            for automation in enabledAutomations {
                lines.append("- \(automation.title); \(automation.frequency)")
            }
        }

        let memoryLines = app.assistantMemory.relevant(for: prompt).map {
            "- [\($0.category.rawValue)] \($0.text)"
        }
        return AssistantContext(
            userName: app.user?.firstName ?? "the user",
            lines: lines,
            memoryLines: memoryLines
        )
    }

    private func appendHealthContext(_ summary: HealthSummary, to lines: inout [String]) {
        let analytics = summary.analytics()
        lines.append("USER-APPROVED APPLE HEALTH DERIVED SUMMARY (updated \(summary.updatedAt.formatted(date: .abbreviated, time: .shortened))):")
        lines.append("- Safety: recorded observations and Orbit estimates only; Body Load is not measured psychological stress, readiness, a diagnosis, causation, a risk score, or medical advice. Preserve missing-data and coverage caveats.")

        let todayValues = [
            summary.steps.map { "steps=\(Int($0))" },
            summary.activeEnergyKilocalories.map { "active energy=\(healthNumber($0, digits: 0)) kcal" },
            summary.exerciseMinutes.map { "exercise=\(healthNumber($0, digits: 0)) min" },
            summary.standHours.map { "stand=\(healthNumber($0, digits: 0)) hr" },
            summary.walkingRunningDistanceMiles.map { "distance=\(healthNumber($0, digits: 1)) mi" }
        ].compactMap { $0 }
        lines.append(todayValues.isEmpty
            ? "- Today so far: no approved activity values returned."
            : "- Today so far (partial day): " + todayValues.joined(separator: "; "))

        lines.append("- Overall completed-day comparison: \(analytics.overallTrend.title). \(analytics.overallTrend.detail)")
        for comparison in analytics.overallTrend.comparisons {
            lines.append("- weekly comparison \(comparison.title): recent 7 completed-day average=\(healthNumber(comparison.currentAverage, digits: 1)) \(comparison.unit); previous 7=\(healthNumber(comparison.previousAverage, digits: 1)) \(comparison.unit); change=\(signedHealthPercent(comparison.percentChange)); recorded coverage met the local 3-day-per-period minimum")
        }

        let load = analytics.bodyLoad
        lines.append("- Body Load estimate: level=\(load.level.title); index=\(load.index.map(String.init) ?? "unavailable/collecting"); confidence=\(load.confidence?.rawValue ?? "unavailable"); \(load.detail)")
        for factor in load.factors {
            lines.append("- Body Load factor \(factor.title): current=\(healthNumber(factor.currentValue, digits: 1)) \(factor.unit); personal median=\(healthNumber(factor.baselineValue, digits: 1)) \(factor.unit); difference=\(signedHealthPercent(factor.percentDifference)); baseline days=\(factor.baselineDays); state=\(factor.state.rawValue)")
        }

        for series in summary.metricSeries {
            let points = series.points(for: .sevenDays)
            guard !points.isEmpty else { continue }
            let average = points.reduce(0) { $0 + $1.value } / Double(points.count)
            let latest = points.max { $0.date < $1.date }
            lines.append("- 7-day signal \(series.metric.title): average=\(healthNumber(average, digits: series.metric.fractionDigits)) \(series.metric.unit); latest=\(latest.map { healthNumber($0.value, digits: series.metric.fractionDigits) } ?? "unavailable") \(series.metric.unit); recorded days=\(points.count)")
        }

        let recentNights = summary.sleepHistory
            .filter { HealthTimeRange.sevenDays.contains($0.sleepDay) }
            .sorted { $0.endDate < $1.endDate }
        if let latest = summary.sleepHistory.max(by: { $0.endDate < $1.endDate }) {
            lines.append("- Latest sleep: start=\(latest.startDate.formatted(date: .abbreviated, time: .shortened)); end=\(latest.endDate.formatted(date: .abbreviated, time: .shortened)); asleep=\(healthDuration(latest.asleepDuration)); in-bed=\(latest.inBedDuration.map(healthDuration) ?? "unavailable"); efficiency=\(latest.efficiency.map { healthNumber($0, digits: 0) + "%" } ?? "unavailable because coherent in-bed data was not returned"); REM=\(healthDuration(latest.remDuration)); core=\(healthDuration(latest.coreDuration)); deep=\(healthDuration(latest.deepDuration)); awake=\(healthDuration(latest.awakeDuration)); awakenings=\(latest.awakenings)")
        } else {
            lines.append("- Sleep: no recent approved nightly records returned.")
        }
        if !recentNights.isEmpty {
            let averageSleep = recentNights.reduce(0) { $0 + $1.asleepDuration } / Double(recentNights.count)
            let averageDeep = recentNights.reduce(0) { $0 + $1.deepDuration } / Double(recentNights.count)
            lines.append("- Last 7 recorded sleep days: nights=\(recentNights.count); average asleep=\(healthDuration(averageSleep)); average deep=\(healthDuration(averageDeep))")
        }

        if let mindfulness = summary.mindfulness {
            lines.append("- Mindfulness: today=\(healthNumber(mindfulness.todayMinutes, digits: 0)) min; last 7 days=\(healthNumber(mindfulness.sevenDayMinutes, digits: 0)) min across \(mindfulness.sevenDaySessions) recorded sessions")
        }
        let recentWorkouts = summary.workouts.filter { HealthTimeRange.sevenDays.contains($0.startedAt) }
        if !recentWorkouts.isEmpty {
            let minutes = recentWorkouts.reduce(0) { $0 + $1.duration } / 60
            lines.append("- Workouts in last 7 days: count=\(recentWorkouts.count); total duration=\(healthNumber(minutes, digits: 0)) min")
        }
    }

    private func healthNumber(_ value: Double, digits: Int) -> String {
        value.formatted(.number.precision(.fractionLength(digits)))
    }

    private func signedHealthPercent(_ value: Double) -> String {
        (value > 0 ? "+" : "") + healthNumber(value, digits: 0) + "%"
    }

    private func healthDuration(_ seconds: TimeInterval) -> String {
        let totalMinutes = max(0, Int((seconds / 60).rounded()))
        return "\(totalMinutes / 60)h \(totalMinutes % 60)m"
    }
}
