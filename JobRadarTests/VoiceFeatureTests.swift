import Foundation
import XCTest
@testable import JobRadar

final class WatchVoiceProtocolTests: XCTestCase {
    func testRequestRoundTripsThroughPropertyListMessage() throws {
        let request = WatchVoiceRequest(
            requestID: UUID(uuidString: "AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE")!
        )

        let message = WatchVoiceProtocol.requestMessage(request)

        XCTAssertFalse(message.isEmpty)
        XCTAssertEqual(WatchVoiceProtocol.request(from: message), request)
        XCTAssertNil(WatchVoiceProtocol.bootstrap(from: message))
        XCTAssertNil(WatchVoiceProtocol.failure(from: message))
        XCTAssertNoThrow(try PropertyListSerialization.data(
            fromPropertyList: message,
            format: .binary,
            options: 0
        ))
    }

    func testBootstrapRoundTripsWithoutLosingCredentialMetadata() {
        let bootstrap = WatchVoiceBootstrap(
            clientSecretValue: "ek_test_short_lived",
            expiresAt: Date(timeIntervalSince1970: 1_786_439_400),
            model: "gpt-realtime-test",
            requestID: UUID(uuidString: "11111111-2222-3333-4444-555555555555")!
        )

        let decoded = WatchVoiceProtocol.bootstrap(
            from: WatchVoiceProtocol.bootstrapMessage(bootstrap)
        )

        XCTAssertEqual(decoded, bootstrap)
    }

    func testFailureRoundTripsWithTypedCodeAndLocalizedMessage() {
        let failure = WatchVoiceFailure(
            requestID: UUID(uuidString: "99999999-8888-7777-6666-555555555555")!,
            code: .phoneNotReady,
            message: "Connect OpenAI on your iPhone."
        )

        let decoded = WatchVoiceProtocol.failure(
            from: WatchVoiceProtocol.failureMessage(failure)
        )

        XCTAssertEqual(decoded, failure)
        XCTAssertEqual(decoded?.errorDescription, failure.message)
    }

    func testUnsupportedVersionsAreRejectedForEveryMessageType() {
        var request = WatchVoiceRequest()
        request.version = WatchVoiceRequest.currentVersion + 1

        var bootstrap = WatchVoiceBootstrap(
            clientSecretValue: "ek_test",
            expiresAt: Date(timeIntervalSince1970: 2_000_000_000),
            model: "gpt-realtime-test",
            requestID: request.requestID
        )
        bootstrap.version = WatchVoiceBootstrap.currentVersion + 1

        var failure = WatchVoiceFailure(
            requestID: request.requestID,
            code: .bootstrapFailed,
            message: "Unsupported"
        )
        failure.version = WatchVoiceFailure.currentVersion + 1

        XCTAssertNil(WatchVoiceProtocol.request(
            from: WatchVoiceProtocol.requestMessage(request)
        ))
        XCTAssertNil(WatchVoiceProtocol.bootstrap(
            from: WatchVoiceProtocol.bootstrapMessage(bootstrap)
        ))
        XCTAssertNil(WatchVoiceProtocol.failure(
            from: WatchVoiceProtocol.failureMessage(failure)
        ))
    }

    func testBootstrapUsabilityRequiresValidityBeyondSafetyWindow() {
        let now = Date(timeIntervalSince1970: 1_786_435_200)
        let requestID = UUID()

        let comfortablyValid = WatchVoiceBootstrap(
            clientSecretValue: "ek_test",
            expiresAt: now.addingTimeInterval(16),
            model: "gpt-realtime-test",
            requestID: requestID
        )
        let exactlyAtBoundary = WatchVoiceBootstrap(
            clientSecretValue: "ek_test",
            expiresAt: now.addingTimeInterval(15),
            model: "gpt-realtime-test",
            requestID: requestID
        )
        let expired = WatchVoiceBootstrap(
            clientSecretValue: "ek_test",
            expiresAt: now.addingTimeInterval(-1),
            model: "gpt-realtime-test",
            requestID: requestID
        )

        XCTAssertTrue(comfortablyValid.isUsable(at: now, minimumValidity: 15))
        XCTAssertFalse(exactlyAtBoundary.isUsable(at: now, minimumValidity: 15))
        XCTAssertFalse(expired.isUsable(at: now, minimumValidity: 0))
        XCTAssertTrue(exactlyAtBoundary.isUsable(at: now, minimumValidity: 14))
    }

    func testBootstrapUsabilityRejectsMissingCredentialOrModel() {
        let now = Date(timeIntervalSince1970: 1_786_435_200)
        let expiry = now.addingTimeInterval(600)

        XCTAssertFalse(WatchVoiceBootstrap(
            clientSecretValue: "",
            expiresAt: expiry,
            model: "gpt-realtime-test",
            requestID: UUID()
        ).isUsable(at: now))
        XCTAssertFalse(WatchVoiceBootstrap(
            clientSecretValue: "ek_test",
            expiresAt: expiry,
            model: "",
            requestID: UUID()
        ).isUsable(at: now))
    }
}

final class RealtimeSessionConfigurationPayloadTests: XCTestCase {
    func testMintingPayloadContainsFullDuplexPCMAndServerVADConfiguration() throws {
        let payload = RealtimeSessionConfigurationPayload.make(
            model: "gpt-realtime-test",
            instructions: "Use the supplied Orbit context."
        )

        XCTAssertEqual(payload["type"] as? String, "realtime")
        XCTAssertEqual(payload["model"] as? String, "gpt-realtime-test")
        XCTAssertEqual(payload["instructions"] as? String, "Use the supplied Orbit context.")
        XCTAssertEqual(payload["output_modalities"] as? [String], ["audio"])
        XCTAssertEqual(payload["max_output_tokens"] as? Int, 1_200)

        let audio = try XCTUnwrap(payload["audio"] as? [String: Any])
        let input = try XCTUnwrap(audio["input"] as? [String: Any])
        let inputFormat = try XCTUnwrap(input["format"] as? [String: Any])
        XCTAssertEqual(inputFormat["type"] as? String, "audio/pcm")
        XCTAssertEqual(inputFormat["rate"] as? Int, 24_000)

        let turnDetection = try XCTUnwrap(input["turn_detection"] as? [String: Any])
        XCTAssertEqual(turnDetection["type"] as? String, "semantic_vad")
        XCTAssertEqual(turnDetection["create_response"] as? Bool, true)
        XCTAssertEqual(turnDetection["interrupt_response"] as? Bool, true)

        let output = try XCTUnwrap(audio["output"] as? [String: Any])
        let outputFormat = try XCTUnwrap(output["format"] as? [String: Any])
        XCTAssertEqual(outputFormat["type"] as? String, "audio/pcm")
        XCTAssertEqual(outputFormat["rate"] as? Int, 24_000)
        XCTAssertEqual(output["voice"] as? String, "marin")
    }

    func testSessionUpdatePayloadOmitsAnAbsentOrEmptyModel() {
        let nilModel = RealtimeSessionConfigurationPayload.make(
            model: nil,
            instructions: "Instructions"
        )
        let emptyModel = RealtimeSessionConfigurationPayload.make(
            model: "",
            instructions: "Instructions"
        )

        XCTAssertNil(nilModel["model"])
        XCTAssertNil(emptyModel["model"])
    }
}

final class OrbitPendingLaunchStoreTests: XCTestCase {
    func testVoiceLaunchRequestIsConsumedExactlyOnce() throws {
        let suiteName = "OrbitPendingLaunchStoreTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        XCTAssertNil(OrbitPendingLaunchStore.consume(defaults: defaults))

        OrbitPendingLaunchStore.request(.voice, defaults: defaults)

        XCTAssertEqual(OrbitPendingLaunchStore.consume(defaults: defaults), .voice)
        XCTAssertNil(OrbitPendingLaunchStore.consume(defaults: defaults))
    }

    func testQuickTaskLaunchRequestIsConsumedExactlyOnce() throws {
        let suiteName = "OrbitPendingQuickTaskLaunchStoreTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        OrbitPendingLaunchStore.request(.quickTaskCapture, defaults: defaults)

        XCTAssertEqual(OrbitPendingLaunchStore.consume(defaults: defaults), .quickTaskCapture)
        XCTAssertNil(OrbitPendingLaunchStore.consume(defaults: defaults))
    }
}

final class TaskWidgetRefreshTests: XCTestCase {
    private var calendar: Calendar { .current }

    func testTimelineHasEntriesForNowAndTheNextTwoMidnights() throws {
        let now = try XCTUnwrap(calendar.date(from: DateComponents(
            year: 2026, month: 12, day: 10, hour: 15, minute: 24
        )))

        let dates = TaskWidgetRefresh.entryDates(from: now)

        XCTAssertEqual(dates.count, 3)
        XCTAssertEqual(dates.first, now)
        let tomorrow = try XCTUnwrap(calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: now)))
        XCTAssertEqual(dates[1], tomorrow)
        XCTAssertEqual(dates[2], calendar.date(byAdding: .day, value: 1, to: tomorrow))
    }

    func testMidnightEntriesStayOnDayStartsAcrossAClockChange() throws {
        // Chile moves its clocks forward at midnight, so 6 Sep 2026 starts at 1 AM.
        var santiago = Calendar(identifier: .gregorian)
        santiago.timeZone = try XCTUnwrap(TimeZone(identifier: "America/Santiago"))
        let now = try XCTUnwrap(santiago.date(from: DateComponents(
            year: 2026, month: 9, day: 5, hour: 22
        )))

        let dates = TaskWidgetRefresh.entryDates(from: now, midnights: 3, calendar: santiago)

        XCTAssertEqual(dates.count, 4)
        for (previous, next) in zip(dates, dates.dropFirst()) {
            XCTAssertLessThan(previous, next)
        }
        for (offset, date) in dates.dropFirst().enumerated() {
            XCTAssertEqual(santiago.startOfDay(for: date), date)
            XCTAssertEqual(santiago.component(.day, from: date), 6 + offset)
        }
    }

    func testFallbackReloadsLeaveMostOfTheDailyBudgetForRealChanges() {
        // WidgetKit allows each widget about 40 to 70 reloads a day.
        let periodicReloadsPerDay = 86_400 / TaskWidgetRefresh.fallbackInterval
        XCTAssertLessThanOrEqual(periodicReloadsPerDay, 24)
    }

    func testOrderingFollowsTheEntryDateAtMidnight() throws {
        let now = try XCTUnwrap(calendar.date(from: DateComponents(
            year: 2026, month: 12, day: 10, hour: 15
        )))
        let midnight = try XCTUnwrap(calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: now)))
        let undated = TaskItem(title: "Undated", priority: .high, updatedAt: now)
        let dueTomorrow = TaskItem(
            title: "Due tomorrow",
            dueDate: calendar.date(byAdding: .hour, value: 10, to: midnight),
            updatedAt: now.addingTimeInterval(-60)
        )
        let dueToday = TaskItem(
            title: "Due today",
            dueDate: calendar.date(byAdding: .hour, value: -6, to: now),
            updatedAt: now.addingTimeInterval(-120)
        )

        let afternoon = SharedTaskStore.prioritized([undated, dueTomorrow, dueToday], at: now)
        XCTAssertEqual(afternoon.map(\.title), ["Due today", "Undated", "Due tomorrow"])
        XCTAssertFalse(dueToday.isOverdue(at: now))
        XCTAssertTrue(dueToday.isDueToday(at: now))

        let atMidnight = SharedTaskStore.prioritized([undated, dueTomorrow, dueToday], at: midnight)
        XCTAssertEqual(atMidnight.map(\.title), ["Due today", "Due tomorrow", "Undated"])
        XCTAssertTrue(dueToday.isOverdue(at: midnight))
        XCTAssertTrue(dueTomorrow.isDueToday(at: midnight))
    }

    func testUnreadableStoreIsNotMistakenForAnEmptyList() throws {
        let suiteName = "com.hetpatel.jobradar.tests.unreadable.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        XCTAssertEqual(SharedTaskStore.loadIfReadable(from: defaults), [])

        defaults.set(Data("not a task list".utf8), forKey: SharedTaskStore.storageKey)
        XCTAssertNil(SharedTaskStore.loadIfReadable(from: defaults))
        XCTAssertEqual(SharedTaskStore.load(from: defaults), [])
    }
}
