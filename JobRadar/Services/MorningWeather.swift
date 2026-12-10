import CoreLocation
import Foundation
import os
import UIKit
import UserNotifications
import WeatherKit

// MARK: - Forecast

/// One day of Apple Weather for the morning brief. Saved on the device so a
/// brief can be rebuilt without the network.
struct MorningForecast: Codable, Equatable {
    struct Hour: Codable, Equatable {
        var date: Date
        var precipitationChance: Double
    }

    /// The day the forecast covers, from its first moment to the next day's.
    var start: Date
    var end: Date
    /// Apple Weather's own words, such as "Mostly Cloudy".
    var condition: String
    var highCelsius: Double
    var lowCelsius: Double
    /// 0 to 1.
    var precipitationChance: Double
    /// rain, snow, sleet, hail or mixed rain and snow. Nil when none is expected.
    var precipitation: String?
    /// That day's hours, to say when rain is likely to start.
    var hours: [Hour]
    var latitude: Double
    var longitude: Double
    var fetchedAt: Date

    /// A forecast fetched longer than this before the brief arrives is left
    /// out rather than risk being wrong.
    static let maximumAge: TimeInterval = 24 * 60 * 60

    func covers(_ date: Date) -> Bool {
        start <= date && date < end
    }

    static func forBrief(at date: Date, in forecasts: [MorningForecast]) -> MorningForecast? {
        forecasts
            .filter { $0.covers(date) && date.timeIntervalSince($0.fetchedAt) <= maximumAge }
            .max { $0.fetchedAt < $1.fetchedAt }
    }
}

extension MorningBriefBuilder {
    /// A daily chance below this is not worth a mention.
    static let mentionedPrecipitationChance = 0.3
    /// The first hour at or above this is when rain is "likely".
    static let likelyHourlyChance = 0.5

    /// "Mostly cloudy, high 54°, low 39°. 70% chance of rain around 3:00 PM."
    /// Temperatures follow the phone's region and temperature setting.
    static func weatherLine(
        _ forecast: MorningForecast,
        at date: Date,
        calendar: Calendar,
        locale: Locale = .autoupdatingCurrent
    ) -> String {
        let high = temperature(forecast.highCelsius, locale: locale)
        let low = temperature(forecast.lowCelsius, locale: locale)
        var line = "\(sentenceCase(forecast.condition)), high \(high), low \(low)."
        guard forecast.precipitationChance >= mentionedPrecipitationChance else { return line }

        let percent = Int((forecast.precipitationChance * 100).rounded())
        line += " \(percent)% chance of \(forecast.precipitation ?? "precipitation")"
        let briefHour = calendar.dateInterval(of: .hour, for: date)?.start ?? date
        if let likely = forecast.hours
            .sorted(by: { $0.date < $1.date })
            .first(where: { $0.date >= briefHour && $0.precipitationChance >= likelyHourlyChance }),
           likely.date > briefHour {
            line += " around \(timeText(likely.date, calendar: calendar))"
        }
        return line + "."
    }

    static func temperature(_ celsius: Double, locale: Locale) -> String {
        let unit = UnitTemperature(forLocale: locale, usage: .weather)
        let value = Measurement(value: celsius, unit: UnitTemperature.celsius).converted(to: unit).value.rounded()
        // Avoids "-0°".
        return "\(value == 0 ? 0 : Int(value))°"
    }

    private static func sentenceCase(_ text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let first = trimmed.first else { return "Weather" }
        return first.uppercased() + trimmed.dropFirst().lowercased()
    }
}

// MARK: - Fetching

/// Keeps an approximate location and the next few days of Apple Weather on
/// the device for the morning brief.
///
/// WeatherKit answers in a background refresh, but a new location needs Orbit
/// on screen (location access is only while using the app), so a background
/// refresh reuses the last location Orbit saw.
@MainActor
final class MorningWeatherService: NSObject, ObservableObject {
    static let shared = MorningWeatherService()

    @Published private(set) var forecasts: [MorningForecast]
    @Published private(set) var authorization: CLAuthorizationStatus = .notDetermined
    /// Set when the last fetch failed, cleared by the next one that works.
    @Published private(set) var lastFailure: Date?

    struct SavedLocation: Codable, Equatable {
        var latitude: Double
        var longitude: Double
        var savedAt: Date
    }

    private enum Key {
        static let location = "orbit.weather.location"
        static let forecasts = "orbit.weather.forecasts"
        static let askedForLocation = "orbit.weather.askedForLocation"
    }

    /// A fetch younger than this is reused.
    private static let refetchAfter: TimeInterval = 3 * 60 * 60
    /// A location younger than this is reused.
    private static let relocateAfter: TimeInterval = 60 * 60
    /// After a failed fetch, waits this long before trying again.
    private static let retryAfter: TimeInterval = 15 * 60
    /// Moving farther than this fetches again right away.
    private static let refetchDistance: CLLocationDistance = 15_000

    private let manager = CLLocationManager()
    private let defaults = UserDefaults.standard
    private let logger = Logger(subsystem: "com.hetpatel.jobradar", category: "Weather")
    private var fetching: Task<Void, Never>?
    private var isAskingForLocation = false

    private override init() {
        forecasts = Self.decode([MorningForecast].self, from: UserDefaults.standard.data(forKey: Key.forecasts)) ?? []
        super.init()
        manager.delegate = self
        // About a kilometer is plenty for weather and keeps the exact spot private.
        manager.desiredAccuracy = kCLLocationAccuracyReduced
        authorization = manager.authorizationStatus
    }

    var savedLocation: SavedLocation? {
        Self.decode(SavedLocation.self, from: defaults.data(forKey: Key.location))
    }

    var hasLocationAccess: Bool {
        authorization == .authorizedWhenInUse || authorization == .authorizedAlways
    }

    /// True when the morning brief is on and set to include the weather.
    var isWanted: Bool {
        let settings = DailySummarySettings.load()
        return settings.morning.isEnabled && settings.morning.includesWeather
    }

    // MARK: Triggers

    /// Orbit came on screen: refresh the location and the forecast if they
    /// are old, and ask for location once if the brief wants weather.
    /// `mayAsk` is false while another screen (sign-in, Quick Add) has the
    /// owner's attention.
    func appBecameActive(mayAsk: Bool) async {
        authorization = manager.authorizationStatus
        guard isWanted else { return }
        if hasLocationAccess {
            refreshLocationIfNeeded()
            await refreshForecastIfNeeded()
        } else if authorization == .notDetermined, mayAsk {
            await askForLocationOnce()
        }
    }

    /// Setup asked about weather and the owner skipped it: don't ask again on
    /// a later launch. Settings can still ask.
    func markLocationQuestionAnswered() {
        defaults.set(true, forKey: Key.askedForLocation)
    }

    /// Shows the system location prompt. Settings and setup call this directly.
    func requestLocationAccess() {
        defaults.set(true, forKey: Key.askedForLocation)
        manager.requestWhenInUseAuthorization()
    }

    /// Fetches a new forecast unless a recent one is for the same place.
    /// Safe to call from a background refresh.
    func refreshForecastIfNeeded(now: Date = .now, force: Bool = false) async {
        if let fetching {
            await fetching.value
            if !force { return }
        }
        guard isWanted, let location = savedLocation else { return }
        if !force {
            if let latest = forecasts.map(\.fetchedAt).max(),
               now.timeIntervalSince(latest) < Self.refetchAfter,
               isSamePlace(location) {
                return
            }
            if let lastFailure, now.timeIntervalSince(lastFailure) < Self.retryAfter { return }
        }
        let task = Task { await fetch(for: location, now: now) }
        fetching = task
        await task.value
        fetching = nil
    }

    // MARK: Work

    private func askForLocationOnce() async {
        guard !isAskingForLocation, !defaults.bool(forKey: Key.askedForLocation) else { return }
        isAskingForLocation = true
        defer { isAskingForLocation = false }
        // Only once the notification question is settled, so two system
        // prompts never stack on top of each other.
        let notifications = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
        guard notifications == .authorized || notifications == .provisional else { return }
        try? await Task.sleep(for: .seconds(1.5))
        guard UIApplication.shared.applicationState == .active,
              manager.authorizationStatus == .notDetermined else { return }
        requestLocationAccess()
    }

    private func refreshLocationIfNeeded() {
        guard hasLocationAccess else { return }
        if let saved = savedLocation, Date.now.timeIntervalSince(saved.savedAt) < Self.relocateAfter { return }
        manager.requestLocation()
    }

    private func save(_ location: CLLocation) {
        // Rounded to about a kilometer before it is stored.
        let saved = SavedLocation(
            latitude: (location.coordinate.latitude * 100).rounded() / 100,
            longitude: (location.coordinate.longitude * 100).rounded() / 100,
            savedAt: .now
        )
        let moved = !isSamePlace(saved)
        if let data = try? JSONEncoder().encode(saved) {
            defaults.set(data, forKey: Key.location)
        }
        Task { await refreshForecastIfNeeded(force: moved) }
    }

    private func isSamePlace(_ location: SavedLocation) -> Bool {
        guard let latest = forecasts.max(by: { $0.fetchedAt < $1.fetchedAt }) else { return false }
        let here = CLLocation(latitude: location.latitude, longitude: location.longitude)
        let there = CLLocation(latitude: latest.latitude, longitude: latest.longitude)
        return here.distance(from: there) < Self.refetchDistance
    }

    private func fetch(for location: SavedLocation, now: Date) async {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: now)
        guard let end = calendar.date(byAdding: .day, value: 3, to: today) else { return }
        let place = CLLocation(latitude: location.latitude, longitude: location.longitude)
        do {
            let (daily, hourly) = try await WeatherService.shared.weather(
                for: place,
                including: .daily(startDate: today, endDate: end),
                .hourly(startDate: today, endDate: end)
            )
            let days = daily.forecast.map { day in
                Self.Day(
                    start: day.date,
                    condition: day.condition.description,
                    high: day.highTemperature.converted(to: .celsius).value,
                    low: day.lowTemperature.converted(to: .celsius).value,
                    precipitationChance: day.precipitationChance,
                    precipitation: Self.precipitationName(day.precipitation)
                )
            }
            let hours = hourly.forecast.map {
                MorningForecast.Hour(date: $0.date, precipitationChance: $0.precipitationChance)
            }
            let result = Self.forecasts(days: days, hours: hours, location: location, fetchedAt: now)
            guard !result.isEmpty else { return }
            forecasts = result
            lastFailure = nil
            if let data = try? JSONEncoder().encode(result) {
                defaults.set(data, forKey: Key.forecasts)
            }
        } catch {
            lastFailure = now
            logger.error("Weather fetch failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// What the fetch keeps from one day of Apple Weather.
    struct Day {
        var start: Date
        var condition: String
        var high: Double
        var low: Double
        var precipitationChance: Double
        var precipitation: String?
    }

    /// Pairs each day with its hours. A day ends where the next one starts,
    /// so days of 23 or 25 hours (clock changes) come out right.
    nonisolated static func forecasts(
        days: [Day],
        hours: [MorningForecast.Hour],
        location: SavedLocation,
        fetchedAt: Date
    ) -> [MorningForecast] {
        let sorted = days.sorted { $0.start < $1.start }
        return sorted.enumerated().map { index, day in
            let end = index + 1 < sorted.count ? sorted[index + 1].start : day.start.addingTimeInterval(86_400)
            return MorningForecast(
                start: day.start,
                end: end,
                condition: day.condition,
                highCelsius: day.high,
                lowCelsius: day.low,
                precipitationChance: day.precipitationChance,
                precipitation: day.precipitation,
                hours: hours.filter { $0.date >= day.start && $0.date < end },
                latitude: location.latitude,
                longitude: location.longitude,
                fetchedAt: fetchedAt
            )
        }
    }

    nonisolated static func precipitationName(_ precipitation: Precipitation) -> String? {
        switch precipitation {
        case .none: nil
        case .rain: "rain"
        case .snow: "snow"
        case .sleet: "sleet"
        case .hail: "hail"
        case .mixed: "mixed rain and snow"
        @unknown default: nil
        }
    }

    private static func decode<Value: Decodable>(_ type: Value.Type, from data: Data?) -> Value? {
        guard let data else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }
}

extension MorningWeatherService: CLLocationManagerDelegate {
    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        let status = manager.authorizationStatus
        Task { @MainActor in
            self.authorization = status
            guard self.hasLocationAccess, self.isWanted else { return }
            self.refreshLocationIfNeeded()
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let location = locations.last else { return }
        Task { @MainActor in self.save(location) }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        // A failed fix keeps the last saved location. The next time Orbit
        // comes on screen asks again.
    }
}
