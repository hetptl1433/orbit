import SwiftUI

private enum BriefingTint {
    static let agenda = WatchTheme.purple
    static let inbox = Color(red: 90 / 255, green: 170 / 255, blue: 1)
    static let jobs = WatchTheme.amber
    static let money = WatchTheme.green
    static let health = WatchTheme.red
    static let stand = Color(red: 90 / 255, green: 220 / 255, blue: 1)
}

/// The briefing page: one row per iPhone surface, each opening a detail
/// screen. Rows for services not connected on the iPhone say so.
struct WatchBriefingPage: View {
    @EnvironmentObject private var store: WatchTaskStore

    private var briefing: WatchBriefing? { store.briefing }

    var body: some View {
        List {
            if let briefing {
                row(
                    "Agenda",
                    systemImage: "calendar",
                    tint: BriefingTint.agenda,
                    summary: agendaSummary(briefing.events),
                    isAvailable: briefing.events != nil
                ) { WatchAgendaView(events: briefing.events ?? []) }

                row(
                    "Inbox",
                    systemImage: "envelope.fill",
                    tint: BriefingTint.inbox,
                    summary: inboxSummary(briefing.inbox),
                    isAvailable: briefing.inbox != nil
                ) { WatchInboxView(inbox: briefing.inbox) }

                row(
                    "Jobs",
                    systemImage: "briefcase.fill",
                    tint: BriefingTint.jobs,
                    summary: jobsSummary(briefing.jobs),
                    isAvailable: briefing.jobs != nil
                ) { WatchJobsView(jobs: briefing.jobs) }

                row(
                    "Money",
                    systemImage: "dollarsign.circle.fill",
                    tint: BriefingTint.money,
                    summary: moneySummary(briefing.money),
                    isAvailable: briefing.money != nil,
                    isPrivate: true
                ) { WatchMoneyView(money: briefing.money) }

                row(
                    "Health",
                    systemImage: "heart.fill",
                    tint: BriefingTint.health,
                    summary: healthSummary(briefing.health),
                    isAvailable: briefing.health != nil
                ) { WatchHealthView(health: briefing.health) }

                Section {
                    Text("Updated \(briefing.generatedAt, style: .relative) ago")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .listRowBackground(Color.clear)
                }
            } else {
                VStack(spacing: 8) {
                    Image(systemName: "iphone.and.arrow.forward")
                        .font(.title2)
                        .foregroundStyle(.secondary)
                    Text("Open Orbit on your iPhone")
                        .font(.headline)
                        .multilineTextAlignment(.center)
                    Text("Your agenda, Inbox, jobs, money, and health show up here.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 12)
                .listRowBackground(Color.clear)
            }
        }
        .navigationTitle("Briefing")
        .containerBackground(WatchTheme.pageBackground(BriefingTint.inbox), for: .tabView)
        .onAppear { store.requestLatest() }
    }

    @ViewBuilder
    private func row<Destination: View>(
        _ title: String,
        systemImage: String,
        tint: Color,
        summary: String,
        isAvailable: Bool,
        isPrivate: Bool = false,
        @ViewBuilder destination: () -> Destination
    ) -> some View {
        let label = WatchBriefingRowLabel(
            title: title,
            systemImage: systemImage,
            tint: tint,
            summary: isAvailable ? summary : "Connect on iPhone",
            isPrivate: isPrivate && isAvailable
        )
        if isAvailable {
            NavigationLink(destination: destination) { label }
        } else {
            label.opacity(0.6)
        }
    }

    private func agendaSummary(_ events: [WatchBriefing.Event]?) -> String {
        guard let next = events?.first else { return "Nothing else today" }
        if next.isAllDay { return "All day · \(next.title)" }
        return "\(next.start.formatted(date: .omitted, time: .shortened)) · \(next.title)"
    }

    private func inboxSummary(_ inbox: WatchBriefing.Inbox?) -> String {
        guard let inbox else { return "" }
        if inbox.needsActionCount > 0 { return "\(inbox.needsActionCount) need action" }
        if inbox.unreadCount > 0 { return "\(inbox.unreadCount) important unread" }
        return "All caught up"
    }

    private func jobsSummary(_ jobs: WatchBriefing.Jobs?) -> String {
        guard let jobs else { return "" }
        guard jobs.activeCount > 0 else { return "No active applications" }
        var parts = ["\(jobs.activeCount) active"]
        if jobs.interviewingCount > 0 { parts.append("\(jobs.interviewingCount) interviewing") }
        if jobs.offerCount > 0 { parts.append("\(jobs.offerCount) offer\(jobs.offerCount == 1 ? "" : "s")") }
        return parts.joined(separator: " · ")
    }

    private func moneySummary(_ money: WatchBriefing.Money?) -> String {
        guard let money else { return "" }
        return "\(money.cash.formatted(.currency(code: money.currencyCode).precision(.fractionLength(0)))) cash"
    }

    private func healthSummary(_ health: WatchBriefing.Health?) -> String {
        guard let steps = health?.steps else { return "No activity yet today" }
        return "\(Int(steps).formatted()) steps"
    }
}

private struct WatchBriefingRowLabel: View {
    let title: String
    let systemImage: String
    let tint: Color
    let summary: String
    let isPrivate: Bool

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: systemImage)
                .font(.body.weight(.semibold))
                .foregroundStyle(tint)
                .frame(width: 24)
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(.system(.body, design: .rounded).weight(.semibold))
                Text(summary)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .privacySensitive(isPrivate)
            }
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Agenda

private struct WatchAgendaView: View {
    let events: [WatchBriefing.Event]

    private var days: [(day: Date, events: [WatchBriefing.Event])] {
        let calendar = Calendar.current
        let grouped = Dictionary(grouping: events) { calendar.startOfDay(for: max($0.start, .now)) }
        return grouped.keys.sorted().map { ($0, grouped[$0] ?? []) }
    }

    var body: some View {
        List {
            if events.isEmpty {
                Text("Nothing else on your calendar today or tomorrow.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .listRowBackground(Color.clear)
            }
            ForEach(days, id: \.day) { day in
                Section(dayTitle(day.day)) {
                    ForEach(day.events) { event in
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 4) {
                                if event.isImportant {
                                    Circle()
                                        .fill(WatchTheme.amber)
                                        .frame(width: 6, height: 6)
                                        .accessibilityLabel("Important")
                                }
                                Text(timeText(event))
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(BriefingTint.agenda)
                            }
                            Text(event.title)
                                .font(.system(.body, design: .rounded).weight(.semibold))
                                .lineLimit(3)
                            if let location = event.location, !location.isEmpty {
                                Label(location, systemImage: "mappin")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                        }
                        .padding(.vertical, 2)
                    }
                }
            }
        }
        .navigationTitle("Agenda")
        .containerBackground(WatchTheme.pageBackground(BriefingTint.agenda), for: .navigation)
    }

    private func dayTitle(_ day: Date) -> String {
        if Calendar.current.isDateInToday(day) { return "Today" }
        if Calendar.current.isDateInTomorrow(day) { return "Tomorrow" }
        return day.formatted(.dateTime.weekday(.wide).month().day())
    }

    private func timeText(_ event: WatchBriefing.Event) -> String {
        if event.isAllDay { return "All day" }
        let start = event.start.formatted(date: .omitted, time: .shortened)
        guard let end = event.end else { return start }
        return "\(start) – \(end.formatted(date: .omitted, time: .shortened))"
    }
}

// MARK: - Inbox

private struct WatchInboxView: View {
    let inbox: WatchBriefing.Inbox?

    var body: some View {
        List {
            if let inbox, !inbox.messages.isEmpty {
                ForEach(inbox.messages) { message in
                    NavigationLink {
                        WatchMessageView(message: message)
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 4) {
                                if message.needsAction {
                                    Image(systemName: "exclamationmark.circle.fill")
                                        .foregroundStyle(WatchTheme.coral)
                                        .accessibilityLabel("Needs action")
                                } else if !message.isRead {
                                    Circle()
                                        .fill(BriefingTint.inbox)
                                        .frame(width: 6, height: 6)
                                        .accessibilityLabel("Unread")
                                }
                                Text(message.sender)
                                    .font(.caption.weight(.semibold))
                                    .lineLimit(1)
                                Spacer(minLength: 0)
                                Text(message.receivedAt, format: .relative(presentation: .numeric, unitsStyle: .narrow))
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                            Text(message.subject)
                                .font(.system(.footnote, design: .rounded).weight(.semibold))
                                .lineLimit(2)
                        }
                        .padding(.vertical, 2)
                    }
                }
            } else {
                Text("No important mail right now.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .listRowBackground(Color.clear)
            }
        }
        .navigationTitle("Inbox")
        .containerBackground(WatchTheme.pageBackground(BriefingTint.inbox), for: .navigation)
    }
}

private struct WatchMessageView: View {
    let message: WatchBriefing.Message

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                Text(message.subject)
                    .font(.system(.headline, design: .rounded))
                Text("\(message.sender) · \(message.receivedAt.formatted(date: .abbreviated, time: .shortened))")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                if message.needsAction {
                    Label("Needs action", systemImage: "exclamationmark.circle.fill")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(WatchTheme.coral)
                }
                if !message.summary.isEmpty {
                    Text(message.summary)
                        .font(.body)
                }
                Text("Reply from Orbit on your iPhone.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .navigationTitle("Mail")
        .containerBackground(WatchTheme.pageBackground(BriefingTint.inbox), for: .navigation)
    }
}

// MARK: - Jobs

private struct WatchJobsView: View {
    let jobs: WatchBriefing.Jobs?

    var body: some View {
        List {
            if let jobs {
                HStack(spacing: 6) {
                    stat(jobs.activeCount, "Active", tint: .primary)
                    stat(jobs.interviewingCount, "Interview", tint: BriefingTint.jobs)
                    stat(jobs.offerCount, "Offer", tint: WatchTheme.green)
                }
                .listRowBackground(Color.clear)

                ForEach(jobs.highlights) { job in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(job.company)
                            .font(.system(.body, design: .rounded).weight(.semibold))
                            .lineLimit(1)
                        Text(job.role)
                            .font(.caption2)
                            .lineLimit(2)
                        Text(job.status)
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(BriefingTint.jobs)
                        if let next = job.nextDate {
                            Label(
                                "\(job.nextDateIsInterview ? "Interview" : "Follow up") · \(next.formatted(.dateTime.month(.abbreviated).day().hour().minute()))",
                                systemImage: job.nextDateIsInterview ? "person.2.fill" : "arrow.uturn.right"
                            )
                            .font(.caption2)
                            .foregroundStyle(Calendar.current.isDateInToday(next) ? WatchTheme.coral : .secondary)
                        }
                        if !job.nextAction.isEmpty {
                            Text(job.nextAction)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .lineLimit(2)
                        }
                    }
                    .padding(.vertical, 2)
                }

                if jobs.highlights.isEmpty {
                    Text("Track applications in Orbit on your iPhone.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .listRowBackground(Color.clear)
                }
            }
        }
        .navigationTitle("Jobs")
        .containerBackground(WatchTheme.pageBackground(BriefingTint.jobs), for: .navigation)
    }

    private func stat(_ value: Int, _ label: String, tint: Color) -> some View {
        VStack(spacing: 0) {
            Text("\(value)")
                .font(.system(.title3, design: .rounded).weight(.bold))
                .monospacedDigit()
                .foregroundStyle(tint)
            Text(label)
                .font(.system(size: 9, weight: .semibold))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 6)
        .background(.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Money

private struct WatchMoneyView: View {
    let money: WatchBriefing.Money?

    var body: some View {
        List {
            if let money {
                VStack(alignment: .leading, spacing: 2) {
                    Text("CASH")
                        .font(.system(size: 9, weight: .heavy))
                        .tracking(1)
                        .foregroundStyle(.secondary)
                    Text(money.cash, format: currency(money))
                        .font(.system(.title2, design: .rounded).weight(.bold))
                        .monospacedDigit()
                        .minimumScaleFactor(0.6)
                        .lineLimit(1)
                        .privacySensitive()
                    if money.credit > 0 {
                        Text("Cards \(money.credit.formatted(currency(money)))")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .privacySensitive()
                    }
                }
                .listRowBackground(Color.clear)

                Section("This month") {
                    flow("In", money.monthInflow, money: money, tint: WatchTheme.green)
                    flow("Out", money.monthOutflow, money: money, tint: WatchTheme.coral)
                }

                if !money.recent.isEmpty {
                    Section("Recent") {
                        ForEach(money.recent) { transaction in
                            HStack {
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(transaction.name)
                                        .font(.footnote.weight(.semibold))
                                        .lineLimit(1)
                                    if let date = transaction.date {
                                        Text(transaction.pending ? "Pending" : date.formatted(.dateTime.month(.abbreviated).day()))
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                                Spacer(minLength: 4)
                                Text("\(transaction.isInflow ? "+" : "−")\(transaction.amount.formatted(currency(money)))")
                                    .font(.footnote.weight(.semibold))
                                    .monospacedDigit()
                                    .foregroundStyle(transaction.isInflow ? WatchTheme.green : .primary)
                                    .privacySensitive()
                            }
                        }
                    }
                }
            }
        }
        .navigationTitle("Money")
        .containerBackground(WatchTheme.pageBackground(BriefingTint.money), for: .navigation)
    }

    private func currency(_ money: WatchBriefing.Money) -> FloatingPointFormatStyle<Double>.Currency {
        .currency(code: money.currencyCode)
    }

    private func flow(_ label: String, _ value: Double, money: WatchBriefing.Money, tint: Color) -> some View {
        HStack {
            Text(label)
                .foregroundStyle(.secondary)
            Spacer()
            Text(value, format: currency(money))
                .fontWeight(.semibold)
                .monospacedDigit()
                .foregroundStyle(tint)
                .privacySensitive()
        }
        .font(.footnote)
    }
}

// MARK: - Health

private struct WatchHealthView: View {
    let health: WatchBriefing.Health?

    var body: some View {
        ScrollView {
            if let health {
                VStack(spacing: 10) {
                    rings(health)
                        .frame(width: 96, height: 96)

                    VStack(spacing: 6) {
                        metric("Move", value: health.moveKilocalories, goal: health.moveGoal, unit: "cal", tint: BriefingTint.health)
                        metric("Exercise", value: health.exerciseMinutes, goal: health.exerciseGoal, unit: "min", tint: WatchTheme.green)
                        metric("Stand", value: health.standHours, goal: health.standGoal, unit: "hr", tint: BriefingTint.stand)
                    }

                    LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 6) {
                        tile("Steps", health.steps.map { Int($0).formatted() }, systemImage: "figure.walk")
                        tile("Resting", health.restingHeartRate.map { "\(Int($0)) bpm" }, systemImage: "heart.fill")
                        tile("Sleep", health.sleepDuration.map(sleepText), systemImage: "bed.double.fill")
                    }

                    Text("From iPhone · \(health.updatedAt.formatted(date: .omitted, time: .shortened))")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 4)
            }
        }
        .navigationTitle("Health")
        .containerBackground(WatchTheme.pageBackground(BriefingTint.health), for: .navigation)
    }

    private func progress(_ value: Double?, _ goal: Double?, fallback: Double) -> Double {
        guard let value else { return 0 }
        return value / max(goal ?? fallback, 1)
    }

    private func rings(_ health: WatchBriefing.Health) -> some View {
        ZStack {
            WatchProgressRing(progress: progress(health.moveKilocalories, health.moveGoal, fallback: 600), lineWidth: 11, tint: BriefingTint.health)
            WatchProgressRing(progress: progress(health.exerciseMinutes, health.exerciseGoal, fallback: 30), lineWidth: 11, tint: WatchTheme.green)
                .padding(13)
            WatchProgressRing(progress: progress(health.standHours, health.standGoal, fallback: 12), lineWidth: 11, tint: BriefingTint.stand)
                .padding(26)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Activity rings")
    }

    private func metric(_ label: String, value: Double?, goal: Double?, unit: String, tint: Color) -> some View {
        HStack {
            Text(label)
                .font(.footnote)
                .foregroundStyle(.secondary)
            Spacer()
            Text(value.map { goal.map { goal in "\(Int($0))/\(Int(goal)) \(unit)" } ?? "\(Int($0)) \(unit)" } ?? "—")
                .font(.footnote.weight(.semibold))
                .monospacedDigit()
                .foregroundStyle(tint)
        }
        .accessibilityElement(children: .combine)
    }

    private func tile(_ label: String, _ value: String?, systemImage: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Label(label, systemImage: systemImage)
                .font(.caption2)
                .foregroundStyle(.secondary)
            Text(value ?? "—")
                .font(.system(.footnote, design: .rounded).weight(.bold))
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(8)
        .background(.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .accessibilityElement(children: .combine)
    }

    private func sleepText(_ duration: TimeInterval) -> String {
        let minutes = Int(duration / 60)
        return "\(minutes / 60)h \(minutes % 60)m"
    }
}
