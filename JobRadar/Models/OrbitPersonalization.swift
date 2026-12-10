import Foundation
import UserNotifications

/// A screen that can sit in the bottom bar, or at the top of the iPad
/// sidebar. Orbit Chat and More always stay in the bar, so they aren't here.
enum DockTab: String, CaseIterable, Identifiable, Hashable {
    case home, tasks, jobs, inbox, finance, health

    var id: String { rawValue }

    init?(_ tab: AppState.Tab) {
        switch tab {
        case .home: self = .home
        case .tasks: self = .tasks
        case .jobs: self = .jobs
        case .inbox: self = .inbox
        case .finance: self = .finance
        case .health: self = .health
        case .more: return nil
        }
    }

    var tab: AppState.Tab {
        switch self {
        case .home: .home
        case .tasks: .tasks
        case .jobs: .jobs
        case .inbox: .inbox
        case .finance: .finance
        case .health: .health
        }
    }

    var title: String {
        switch self {
        case .home: "Home"
        case .tasks: "To Do"
        case .jobs: "Jobs"
        case .inbox: "Inbox"
        case .finance: "Finance"
        case .health: "Health"
        }
    }

    var symbol: String {
        switch self {
        case .home: "house"
        case .tasks: "checklist"
        case .jobs: "briefcase"
        case .inbox: "tray"
        case .finance: "creditcard"
        case .health: "heart"
        }
    }

    var selectedSymbol: String {
        switch self {
        case .tasks: "checklist"
        default: symbol + ".fill"
        }
    }

    /// One line for the More screen's card.
    var detail: String {
        switch self {
        case .home: "Your day at a glance"
        case .tasks: "Plan what matters next"
        case .jobs: "Track every opportunity"
        case .inbox: "Review important updates"
        case .finance: "Balances and spending"
        case .health: "Activity, sleep and trends"
        }
    }
}

/// What the owner wants Orbit to help with. Setup uses these to pick the
/// bottom bar and to skip pages that don't apply.
enum OrbitGoal: String, CaseIterable, Identifiable, Hashable {
    case jobSearch, organized, money, fitness, email

    var id: String { rawValue }

    var title: String {
        switch self {
        case .jobSearch: "Find a job"
        case .organized: "Stay organized"
        case .money: "Manage money"
        case .fitness: "Health & fitness"
        case .email: "Keep up with email"
        }
    }

    var detail: String {
        switch self {
        case .jobSearch: "Track applications and follow-ups from your email."
        case .organized: "To-dos, alerts and your calendar in one place."
        case .money: "Balances, spending and card payments."
        case .fitness: "Activity, sleep and workouts from Apple Health."
        case .email: "Important mail surfaced and summarized."
        }
    }

    var symbol: String {
        switch self {
        case .jobSearch: "briefcase"
        case .organized: "checklist"
        case .money: "creditcard"
        case .fitness: "heart"
        case .email: "tray"
        }
    }

    /// Screens this goal wants in the bar, most important first.
    var tabs: [DockTab] {
        switch self {
        case .jobSearch: [.jobs, .inbox]
        case .organized: [.tasks]
        case .money: [.finance]
        case .fitness: [.health]
        case .email: [.inbox]
        }
    }
}

/// Pure rules for the bottom bar. Storage lives in `OrbitPersonalization`.
enum OrbitDock {
    /// Spots beside the Orbit button and More. Five items in all is the most
    /// an iPhone tab bar holds comfortably, down to the smallest iPhones.
    static let capacity = 3
    /// Orbit's bar before goals existed, kept for anyone who hasn't chosen.
    static let standard: [DockTab] = [.home, .finance, .health]
    /// Fills spots that goals leave empty.
    static let fillOrder: [DockTab] = [.tasks, .inbox, .finance, .health, .jobs]

    /// Reads a saved bar. Unknown or repeated names are dropped, and an empty
    /// or unreadable value falls back to `standard`.
    static func decode(_ raw: String?) -> [DockTab] {
        var seen = Set<DockTab>()
        let tabs = (raw ?? "")
            .split(separator: ",")
            .compactMap { DockTab(rawValue: $0.trimmingCharacters(in: .whitespaces)) }
            .filter { seen.insert($0).inserted }
        let clamped = Array(tabs.prefix(capacity))
        return clamped.isEmpty ? standard : clamped
    }

    static func encode(_ tabs: [DockTab]) -> String {
        tabs.map(\.rawValue).joined(separator: ",")
    }

    /// Home first, then each goal's main screen in the order the goals were
    /// picked, then their other screens, then useful defaults.
    static func suggested(for goals: [OrbitGoal]) -> [DockTab] {
        guard !goals.isEmpty else { return standard }
        var result: [DockTab] = [.home]
        func add(_ tab: DockTab) {
            if result.count < capacity, !result.contains(tab) { result.append(tab) }
        }
        goals.compactMap(\.tabs.first).forEach(add)
        goals.flatMap { $0.tabs.dropFirst() }.forEach(add)
        fillOrder.forEach(add)
        return result
    }

    /// Screens that live in More, in a stable order.
    static func moreTabs(excluding dock: [DockTab]) -> [DockTab] {
        DockTab.allCases.filter { !dock.contains($0) }
    }

    /// How many of the bar's screens sit left of the Orbit button, which
    /// keeps it centered when More is counted on the right.
    static func leadingCount(for dock: [DockTab]) -> Int {
        (dock.count + 1) / 2
    }

    /// The screen Orbit opens on: Home when it's in the bar, otherwise the
    /// bar's first screen.
    static func launchTab(for dock: [DockTab]) -> DockTab {
        dock.contains(.home) ? .home : (dock.first ?? .home)
    }
}

/// Saved goals and bottom bar. Views read the same keys with `@AppStorage`,
/// so a change here shows up everywhere at once.
enum OrbitPersonalization {
    static let dockKey = "orbit.dock.tabs.v1"
    static let goalsKey = "orbit.goals.v1"
    /// Set once the owner has answered or dismissed the goals question, in
    /// setup or from the Home card.
    static let goalsAskedKey = "orbit.goals.asked"
    /// Notifications were skipped in setup and iOS hasn't asked yet, so the
    /// app shouldn't ask on its own at launch.
    static let skippedNotificationsKey = "orbit.setup.skippedNotifications"

    static func decodeGoals(_ raw: String?) -> [OrbitGoal] {
        var seen = Set<OrbitGoal>()
        return (raw ?? "")
            .split(separator: ",")
            .compactMap { OrbitGoal(rawValue: String($0)) }
            .filter { seen.insert($0).inserted }
    }

    static func encode(_ goals: [OrbitGoal]) -> String {
        goals.map(\.rawValue).joined(separator: ",")
    }

    static func savedGoals(defaults: UserDefaults = .standard) -> [OrbitGoal] {
        decodeGoals(defaults.string(forKey: goalsKey))
    }

    static func dock(defaults: UserDefaults = .standard) -> [DockTab] {
        OrbitDock.decode(defaults.string(forKey: dockKey))
    }

    /// The bar `apply(goals:)` would leave: the current one when the goals
    /// haven't changed and a bar was already saved (it may be hand-tuned),
    /// otherwise the one the goals suggest.
    static func dockAfterApplying(goals: [OrbitGoal], defaults: UserDefaults = .standard) -> [DockTab] {
        if goals == savedGoals(defaults: defaults), defaults.string(forKey: dockKey) != nil {
            return dock(defaults: defaults)
        }
        return OrbitDock.suggested(for: goals)
    }

    static func apply(goals: [OrbitGoal], defaults: UserDefaults = .standard) {
        let dock = dockAfterApplying(goals: goals, defaults: defaults)
        defaults.set(encode(goals), forKey: goalsKey)
        defaults.set(OrbitDock.encode(dock), forKey: dockKey)
        defaults.set(true, forKey: goalsAskedKey)
    }

    /// False only when the owner skipped notifications in setup and hasn't
    /// turned them on since, so launch doesn't overrule that choice.
    static func mayAskForNotificationsAtLaunch(defaults: UserDefaults = .standard) async -> Bool {
        guard defaults.bool(forKey: skippedNotificationsKey) else { return true }
        let status = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
        return status != .notDetermined
    }
}
