import SwiftUI
import UIKit
import UserNotifications
import WeatherKit

/// Lets the owner choose when each summary arrives and what it includes.
/// Every value starts at a default from `DailySummarySettings`; changes are
/// picked up by `DailySummaryCoordinator`, which rebuilds the schedule.
struct DailySummarySettingsView: View {
    private typealias Key = DailySummarySettings.Key
    private typealias Default = DailySummarySettings.Default

    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.colorScheme) private var colorScheme
    @State private var authorization: UNAuthorizationStatus?
    @State private var weatherAttribution: WeatherAttribution?
    @ObservedObject private var weather = MorningWeatherService.shared

    @AppStorage(Key.morningEnabled) private var morningEnabled = true
    @AppStorage(Key.morningMinutes) private var morningMinutes = Default.minutes
    @AppStorage(Key.morningWeather) private var morningWeather = true
    @AppStorage(Key.morningTasks) private var morningTasks = true
    @AppStorage(Key.morningCalendar) private var morningCalendar = true
    @AppStorage(Key.morningEmail) private var morningEmail = true
    @AppStorage(Key.morningSpending) private var morningSpending = false

    @AppStorage(Key.weeklyEnabled) private var weeklyEnabled = true
    @AppStorage(Key.weeklyWeekday) private var weeklyWeekday = Default.weekday
    @AppStorage(Key.weeklyMinutes) private var weeklyMinutes = Default.minutes
    @AppStorage(Key.weeklyComparison) private var weeklyComparison = true
    @AppStorage(Key.weeklyCategories) private var weeklyCategories = true
    @AppStorage(Key.weeklyLargest) private var weeklyLargest = true

    @AppStorage(Key.monthlyEnabled) private var monthlyEnabled = true
    @AppStorage(Key.monthlyDay) private var monthlyDay = Default.monthDay
    @AppStorage(Key.monthlyMinutes) private var monthlyMinutes = Default.minutes
    @AppStorage(Key.monthlyComparison) private var monthlyComparison = true
    @AppStorage(Key.monthlyCategories) private var monthlyCategories = true
    @AppStorage(Key.monthlyLargest) private var monthlyLargest = true

    @AppStorage(Key.showAmounts) private var showAmounts = true

    var body: some View {
        Form {
            permissionSection
            morningSection
            weeklySection
            monthlySection
            privacySection
        }
        .navigationTitle("Daily summaries")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: scenePhase) { await readAuthorization() }
        .task { weatherAttribution = try? await WeatherService.shared.attribution }
    }

    // MARK: Sections

    @ViewBuilder
    private var permissionSection: some View {
        switch authorization {
        case .denied?:
            Section {
                Text("Notifications are off for Orbit, so summaries can't arrive.")
                Button("Open notification settings") {
                    guard let url = URL(string: UIApplication.openNotificationSettingsURLString) else { return }
                    UIApplication.shared.open(url)
                }
            }
        case .notDetermined?:
            Section {
                Button("Allow notifications") {
                    Task {
                        await NotificationManager.shared.requestAuthorization()
                        await readAuthorization()
                    }
                }
            } footer: {
                Text("Summaries need permission to send notifications.")
            }
        default:
            EmptyView()
        }
    }

    private var morningSection: some View {
        Section {
            Toggle("Morning brief", isOn: $morningEnabled)
            if morningEnabled {
                DatePicker("Time", selection: timeBinding($morningMinutes), displayedComponents: .hourAndMinute)
                Toggle("Weather", isOn: $morningWeather)
                if morningWeather {
                    weatherAccessRow
                }
                Toggle("To Dos due and overdue", isOn: $morningTasks)
                Toggle("Calendar", isOn: $morningCalendar)
                Toggle("Important emails", isOn: $morningEmail)
                Toggle("Yesterday's spending", isOn: $morningSpending)
                    .disabled(!showAmounts)
            }
        } header: {
            Text("Morning")
        } footer: {
            VStack(alignment: .leading, spacing: 8) {
                Text(morningFooter)
                if morningEnabled, morningWeather {
                    weatherCredit
                }
            }
        }
        .tint(AppTheme.brand)
    }

    private var weeklySection: some View {
        Section {
            Toggle("Weekly spending", isOn: $weeklyEnabled)
            if weeklyEnabled {
                Picker("Day", selection: $weeklyWeekday) {
                    ForEach(1...7, id: \.self) { weekday in
                        Text(Self.weekdayName(weekday)).tag(weekday)
                    }
                }
                DatePicker("Time", selection: timeBinding($weeklyMinutes), displayedComponents: .hourAndMinute)
                Toggle("Compare with the week before", isOn: $weeklyComparison)
                Toggle("Top categories", isOn: $weeklyCategories)
                Toggle("Biggest charge", isOn: $weeklyLargest)
            }
        } header: {
            Text("Every week")
        } footer: {
            Text("Covers the 7 days before the day it arrives. Needs a bank connected in Finance.")
        }
        .tint(AppTheme.brand)
    }

    private var monthlySection: some View {
        Section {
            Toggle("Monthly spending", isOn: $monthlyEnabled)
            if monthlyEnabled {
                Picker("Day of the month", selection: $monthlyDay) {
                    ForEach(1...Default.latestMonthDay, id: \.self) { day in
                        Text(day.formatted(.number)).tag(day)
                    }
                }
                DatePicker("Time", selection: timeBinding($monthlyMinutes), displayedComponents: .hourAndMinute)
                Toggle("Compare with the month before", isOn: $monthlyComparison)
                Toggle("Top categories", isOn: $monthlyCategories)
                Toggle("Biggest charge", isOn: $monthlyLargest)
            }
        } header: {
            Text("Every month")
        } footer: {
            Text("Covers the whole previous month. Needs a bank connected in Finance.")
        }
        .tint(AppTheme.brand)
    }

    private var privacySection: some View {
        Section {
            Toggle("Show amounts", isOn: $showAmounts)
                .tint(AppTheme.brand)
        } footer: {
            Text("When this is off, spending summaries show changes in percent and category names, but no amounts.")
        }
    }

    private var morningFooter: String {
        var text = "Made on your iPhone from your To Dos, your calendar and the last inbox scan. "
            + "Times follow your phone's time zone. Tap the brief to open Home."
        if morningWeather {
            text += " Weather uses your approximate location, rounded to about a kilometer."
        }
        return text
    }

    @ViewBuilder
    private var weatherAccessRow: some View {
        switch weather.authorization {
        case .notDetermined:
            Button("Allow location for weather") {
                weather.requestLocationAccess()
            }
        case .denied, .restricted:
            VStack(alignment: .leading, spacing: 4) {
                Text("Location is off for Orbit, so the brief can't include weather.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                Button("Open Settings") {
                    guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
                    UIApplication.shared.open(url)
                }
            }
        default:
            if weather.lastFailure != nil {
                Text("Apple Weather didn't answer. Orbit will try again.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
    }

    /// Apple requires its Weather mark and a link to its data sources
    /// wherever WeatherKit data is used.
    @ViewBuilder
    private var weatherCredit: some View {
        if let weatherAttribution {
            HStack(spacing: 6) {
                AsyncImage(
                    url: colorScheme == .dark
                        ? weatherAttribution.combinedMarkDarkURL
                        : weatherAttribution.combinedMarkLightURL
                ) { image in
                    image.resizable().scaledToFit()
                } placeholder: {
                    Text(weatherAttribution.serviceName)
                }
                .frame(height: 12)
                Link("Data sources", destination: weatherAttribution.legalPageURL)
            }
        }
    }

    // MARK: Helpers

    /// Stores a time of day as minutes after midnight, so it means the same
    /// local time in any time zone.
    private func timeBinding(_ minutes: Binding<Int>) -> Binding<Date> {
        Binding(
            get: {
                Calendar.current.date(
                    bySettingHour: minutes.wrappedValue / 60,
                    minute: minutes.wrappedValue % 60,
                    second: 0,
                    of: .now
                ) ?? .now
            },
            set: { date in
                let parts = Calendar.current.dateComponents([.hour, .minute], from: date)
                minutes.wrappedValue = (parts.hour ?? 0) * 60 + (parts.minute ?? 0)
            }
        )
    }

    private static func weekdayName(_ weekday: Int) -> String {
        let symbols = Calendar.current.weekdaySymbols
        return symbols.indices.contains(weekday - 1) ? symbols[weekday - 1] : "\(weekday)"
    }

    private func readAuthorization() async {
        authorization = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
    }
}
