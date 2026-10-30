import Foundation

/// A compact, read-only digest of the iPhone's calendar, Inbox, jobs, money,
/// and health for Apple Watch. Each section is optional: nil means that
/// service isn't connected on the iPhone, so the Watch can say so instead of
/// showing zeros.
struct WatchBriefing: Codable, Equatable, Sendable {
    static let currentVersion = 1

    struct Event: Codable, Hashable, Identifiable, Sendable {
        var id: String
        var title: String
        var start: Date
        var end: Date?
        var location: String?
        var isAllDay: Bool
        var isImportant: Bool
    }

    struct Message: Codable, Hashable, Identifiable, Sendable {
        var id: String
        var sender: String
        var subject: String
        var summary: String
        var receivedAt: Date
        var needsAction: Bool
        var isRead: Bool
    }

    struct Inbox: Codable, Equatable, Sendable {
        var needsActionCount: Int
        var unreadCount: Int
        var messages: [Message]
    }

    struct Job: Codable, Hashable, Identifiable, Sendable {
        var id: Int
        var company: String
        var role: String
        var status: String
        var nextAction: String
        /// The next interview or follow-up, whichever comes first.
        var nextDate: Date?
        var nextDateIsInterview: Bool
    }

    struct Jobs: Codable, Equatable, Sendable {
        var activeCount: Int
        var interviewingCount: Int
        var offerCount: Int
        var highlights: [Job]
    }

    struct Transaction: Codable, Hashable, Identifiable, Sendable {
        var id: String
        var name: String
        /// Always positive; `isInflow` carries the direction.
        var amount: Double
        var isInflow: Bool
        var date: Date?
        var pending: Bool
    }

    struct Money: Codable, Equatable, Sendable {
        var currencyCode: String
        var cash: Double
        var credit: Double
        var monthInflow: Double
        var monthOutflow: Double
        var recent: [Transaction]
    }

    struct Health: Codable, Equatable, Sendable {
        var steps: Double?
        var moveKilocalories: Double?
        var moveGoal: Double?
        var exerciseMinutes: Double?
        var exerciseGoal: Double?
        var standHours: Double?
        var standGoal: Double?
        var restingHeartRate: Double?
        var sleepDuration: TimeInterval?
        var updatedAt: Date
    }

    var version = currentVersion
    var generatedAt: Date
    var events: [Event]?
    var inbox: Inbox?
    var jobs: Jobs?
    var money: Money?
    var health: Health?

    /// True when the content matches, ignoring when it was generated, so the
    /// iPhone can skip resending a briefing that hasn't changed.
    func hasSameContent(as other: WatchBriefing) -> Bool {
        var copy = other
        copy.generatedAt = generatedAt
        return copy == self
    }
}

/// A To Do created on the Watch. The Watch picks the ID, so a retried
/// delivery can't add it twice.
struct WatchNewTask: Codable, Equatable, Sendable {
    var id: UUID
    var title: String
    var dueDate: Date?
    var isHighPriority: Bool
    var createdAt: Date
}

enum WatchBriefingProtocol {
    static let briefingKey = "orbit.watch.briefing.v1"
    static let newTaskKey = "orbit.watch.tasks.new.v1"

    static func context(for briefing: WatchBriefing) throws -> [String: Any] {
        [briefingKey: try JSONEncoder().encode(briefing)]
    }

    static func briefing(from context: [String: Any]) -> WatchBriefing? {
        guard let data = context[briefingKey] as? Data,
              let briefing = try? JSONDecoder().decode(WatchBriefing.self, from: data),
              briefing.version == WatchBriefing.currentVersion else {
            return nil
        }
        return briefing
    }

    static func newTaskMessage(_ task: WatchNewTask) -> [String: Any] {
        guard let data = try? JSONEncoder().encode(task) else { return [:] }
        return [newTaskKey: data]
    }

    static func newTask(from message: [String: Any]) -> WatchNewTask? {
        guard let data = message[newTaskKey] as? Data,
              let task = try? JSONDecoder().decode(WatchNewTask.self, from: data) else {
            return nil
        }
        let title = task.title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return nil }
        var value = task
        value.title = String(title.prefix(200))
        return value
    }
}
