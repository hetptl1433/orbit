import AppIntents
import SwiftUI
import WidgetKit

// MARK: - Configuration

/// Edit Widget choices: what this widget treats as important.
struct AlertsWidgetConfiguration: WidgetConfigurationIntent {
    static var title: LocalizedStringResource = "Orbit Alerts"
    static var description = IntentDescription("Choose what counts as important.")

    @Parameter(title: "To Dos due soon or overdue", default: true)
    var includesTasks: Bool

    @Parameter(title: "Events starting soon", default: true)
    var includesCalendar: Bool

    @Parameter(title: "Important emails", default: true)
    var includesEmail: Bool

    @Parameter(title: "Card payments due", default: true)
    var includesCardPayments: Bool

    var options: ImportantAlertOptions {
        ImportantAlertOptions(
            tasks: includesTasks,
            calendar: includesCalendar,
            email: includesEmail,
            cardPayments: includesCardPayments
        )
    }
}

// MARK: - Timeline

struct AlertsEntry: TimelineEntry {
    let date: Date
    let alerts: [ImportantAlert]

    static var sample: AlertsEntry {
        let now = Date.now
        return AlertsEntry(date: now, alerts: [
            ImportantAlert(
                id: "sample-event", kind: .event, title: "Team standup",
                detail: ImportantAlerts.timeText(now.addingTimeInterval(25 * 60), calendar: .current),
                titleIsPrivate: false, detailIsPrivate: false, route: "orbit://home", rank: 0, order: now
            ),
            ImportantAlert(
                id: "sample-overdue", kind: .overdueTasks, title: "2 overdue To Dos",
                detail: "Send the invoice", titleIsPrivate: false, detailIsPrivate: false,
                route: "orbit://tasks", rank: 1, order: now
            ),
            ImportantAlert(
                id: "sample-emails", kind: .emails, title: "3 important emails",
                detail: "From Maya, Chase +1", titleIsPrivate: false, detailIsPrivate: false,
                route: "orbit://inbox", rank: 4, order: now
            )
        ])
    }
}

struct AlertsProvider: AppIntentTimelineProvider {
    func placeholder(in context: Context) -> AlertsEntry {
        .sample
    }

    func snapshot(for configuration: AlertsWidgetConfiguration, in context: Context) async -> AlertsEntry {
        let entry = makeEntry(at: .now, options: configuration.options)
        // The widget gallery shows an example rather than an empty card.
        return context.isPreview && entry.alerts.isEmpty ? .sample : entry
    }

    func timeline(for configuration: AlertsWidgetConfiguration, in context: Context) async -> Timeline<AlertsEntry> {
        let now = Date.now
        let tasks = SharedTaskStore.load()
        let snapshot = ImportantAlertsStore.load()
        let entries = ImportantAlerts.changeDates(from: now, tasks: tasks, snapshot: snapshot).map { date in
            AlertsEntry(
                date: date,
                alerts: ImportantAlerts.make(at: date, tasks: tasks, snapshot: snapshot, options: configuration.options)
            )
        }
        return Timeline(entries: entries, policy: .after(TaskWidgetRefresh.nextReload(after: now)))
    }

    private func makeEntry(at date: Date, options: ImportantAlertOptions) -> AlertsEntry {
        AlertsEntry(
            date: date,
            alerts: ImportantAlerts.make(
                at: date,
                tasks: SharedTaskStore.load(),
                snapshot: ImportantAlertsStore.load(),
                options: options
            )
        )
    }
}

// MARK: - Widget

struct OrbitAlertsWidget: Widget {
    let kind = ImportantAlertsStore.widgetKind

    var body: some WidgetConfiguration {
        AppIntentConfiguration(kind: kind, intent: AlertsWidgetConfiguration.self, provider: AlertsProvider()) { entry in
            AlertsWidgetView(entry: entry)
        }
        .configurationDisplayName("Orbit Alerts")
        .description("What needs you soon: overdue To Dos, events about to start, important emails and card payments.")
        .supportedFamilies([.systemSmall, .systemMedium])
    }
}

struct AlertsWidgetView: View {
    @Environment(\.widgetFamily) private var family
    let entry: AlertsEntry

    private var isSmall: Bool { family == .systemSmall }
    private var limit: Int { isSmall ? 3 : 4 }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
                .padding(.bottom, isSmall ? 7 : 9)

            if entry.alerts.isEmpty {
                allClear
            } else {
                let visible = Array(entry.alerts.prefix(limit))
                VStack(alignment: .leading, spacing: isSmall ? 6 : 7) {
                    ForEach(visible) { alert in
                        if isSmall {
                            AlertWidgetRow(alert: alert, compact: true)
                        } else if let url = URL(string: alert.route) {
                            Link(destination: url) {
                                AlertWidgetRow(alert: alert, compact: false)
                            }
                        }
                    }
                }
                Spacer(minLength: 0)
            }
        }
        // A small widget has one tap target: the most urgent alert.
        .widgetURL(URL(string: entry.alerts.first?.route ?? "orbit://home"))
        .containerBackground(for: .widget) {
            OrbitWidgetBackground()
        }
    }

    private var header: some View {
        HStack(spacing: 6) {
            Image(systemName: "bell.badge.fill")
                .font(.caption2.weight(.bold))
                .foregroundStyle(OrbitWidgetTheme.coral)
            Text("ALERTS")
                .font((isSmall ? Font.caption2 : Font.caption).weight(.heavy))
                .tracking(0.8)
                .foregroundStyle(OrbitWidgetTheme.text)
                .lineLimit(1)
            Spacer(minLength: 2)
            if !entry.alerts.isEmpty {
                Text("\(entry.alerts.count)")
                    .font(.caption2.weight(.bold).monospacedDigit())
                    .foregroundStyle(Color.white)
                    .padding(.horizontal, 6)
                    .frame(minWidth: 20, minHeight: 20)
                    .background(OrbitWidgetTheme.brandGradient, in: Capsule())
                    .accessibilityLabel("\(entry.alerts.count) alerts")
            }
        }
    }

    private var allClear: some View {
        VStack(alignment: .leading, spacing: 6) {
            Spacer(minLength: 0)
            ZStack {
                Circle()
                    .fill(OrbitWidgetTheme.red.opacity(0.13))
                Circle()
                    .strokeBorder(OrbitWidgetTheme.red.opacity(0.5), lineWidth: 1)
                Image(systemName: "checkmark")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(OrbitWidgetTheme.coral)
            }
            .frame(width: 34, height: 34)
            Text("All clear")
                .font(.subheadline.weight(.bold))
                .foregroundStyle(OrbitWidgetTheme.text)
            Text("Nothing urgent right now.")
                .font(.caption2)
                .foregroundStyle(OrbitWidgetTheme.secondaryText)
                .lineLimit(2)
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct AlertWidgetRow: View {
    let alert: ImportantAlert
    var compact: Bool

    private var isUrgent: Bool {
        alert.kind == .overdueTasks || (alert.kind == .event && alert.detail == "Now")
    }

    var body: some View {
        HStack(alignment: .top, spacing: 7) {
            Image(systemName: alert.symbol)
                .font(.caption2.weight(.bold))
                .foregroundStyle(isUrgent ? OrbitWidgetTheme.brightRed : OrbitWidgetTheme.coral)
                .frame(width: 14)
                .padding(.top, 1)
            VStack(alignment: .leading, spacing: 1) {
                Text(alert.title)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(OrbitWidgetTheme.text)
                    .lineLimit(1)
                    .privacySensitive(alert.titleIsPrivate)
                if let detail = alert.detail {
                    Text(detail)
                        .font(.caption2.weight(isUrgent ? .semibold : .regular))
                        .foregroundStyle(isUrgent ? OrbitWidgetTheme.coral : OrbitWidgetTheme.secondaryText)
                        .lineLimit(1)
                        .privacySensitive(alert.detailIsPrivate)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .accessibilityElement(children: .combine)
    }
}
