import XCTest
@testable import JobRadar

final class OrbitPersonalizationTests: XCTestCase {
    private var defaults: UserDefaults!
    private var suiteName: String!

    override func setUp() {
        super.setUp()
        suiteName = "OrbitPersonalizationTests.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suiteName)
        defaults = nil
        super.tearDown()
    }

    // MARK: Decoding

    func testMissingOrUnreadableBarFallsBackToTodaysBar() {
        XCTAssertEqual(OrbitDock.decode(nil), [.home, .finance, .health])
        XCTAssertEqual(OrbitDock.decode(""), [.home, .finance, .health])
        XCTAssertEqual(OrbitDock.decode("more,calendar,,"), [.home, .finance, .health])
    }

    func testDecodingDropsUnknownAndRepeatedScreensAndKeepsAtMostThree() {
        XCTAssertEqual(OrbitDock.decode("jobs,unknown,jobs,inbox"), [.jobs, .inbox])
        XCTAssertEqual(OrbitDock.decode("health,tasks,jobs,inbox,finance"), [.health, .tasks, .jobs])
        XCTAssertEqual(OrbitDock.decode(OrbitDock.encode([.tasks, .home])), [.tasks, .home])
    }

    func testGoalsDecodeInPickedOrderWithoutRepeats() {
        XCTAssertEqual(OrbitPersonalization.decodeGoals("money,jobSearch,money,nope"), [.money, .jobSearch])
        XCTAssertEqual(OrbitPersonalization.decodeGoals(nil), [])
    }

    // MARK: Suggestions

    func testNoGoalsKeepsTodaysBar() {
        XCTAssertEqual(OrbitDock.suggested(for: []), OrbitDock.standard)
    }

    func testSuggestedBarStartsWithHomeThenGoalsInPickedOrder() {
        XCTAssertEqual(OrbitDock.suggested(for: [.jobSearch]), [.home, .jobs, .inbox])
        XCTAssertEqual(OrbitDock.suggested(for: [.jobSearch, .money]), [.home, .jobs, .finance])
        XCTAssertEqual(OrbitDock.suggested(for: [.money, .jobSearch]), [.home, .finance, .jobs])
        XCTAssertEqual(OrbitDock.suggested(for: [.fitness, .organized]), [.home, .health, .tasks])
    }

    func testOneGoalIsFilledWithAUsefulDefault() {
        XCTAssertEqual(OrbitDock.suggested(for: [.money]), [.home, .finance, .tasks])
        XCTAssertEqual(OrbitDock.suggested(for: [.organized]), [.home, .tasks, .inbox])
        XCTAssertEqual(OrbitDock.suggested(for: [.email]), [.home, .inbox, .tasks])
    }

    func testSuggestedBarNeverRepeatsOrOverflows() {
        let all = OrbitDock.suggested(for: OrbitGoal.allCases)
        XCTAssertEqual(all.count, OrbitDock.capacity)
        XCTAssertEqual(Set(all).count, all.count)
        XCTAssertEqual(OrbitDock.suggested(for: [.jobSearch, .email]), [.home, .jobs, .inbox])
    }

    // MARK: Layout

    func testOrbitButtonStaysCenteredWithMoreOnTheRight() {
        XCTAssertEqual(OrbitDock.leadingCount(for: [.home, .finance, .health]), 2)
        XCTAssertEqual(OrbitDock.leadingCount(for: [.home, .finance]), 1)
        XCTAssertEqual(OrbitDock.leadingCount(for: [.home]), 1)
    }

    func testMoreHoldsEveryScreenNotInTheBar() {
        XCTAssertEqual(OrbitDock.moreTabs(excluding: [.home, .finance, .health]), [.tasks, .jobs, .inbox])
        XCTAssertEqual(OrbitDock.moreTabs(excluding: [.jobs]).count, DockTab.allCases.count - 1)
    }

    func testOrbitOpensOnHomeOnlyWhenHomeIsInTheBar() {
        XCTAssertEqual(OrbitDock.launchTab(for: [.finance, .home]), .home)
        XCTAssertEqual(OrbitDock.launchTab(for: [.jobs, .tasks]), .jobs)
    }

    func testEveryAppTabExceptMoreMapsToADockTab() {
        for item in DockTab.allCases {
            XCTAssertEqual(DockTab(item.tab), item)
        }
        XCTAssertNil(DockTab(.more))
    }

    // MARK: Saving goals

    func testApplyingGoalsSetsTheSuggestedBarTheFirstTime() {
        OrbitPersonalization.apply(goals: [.fitness], defaults: defaults)
        XCTAssertEqual(OrbitPersonalization.dock(defaults: defaults), [.home, .health, .tasks])
        XCTAssertEqual(OrbitPersonalization.savedGoals(defaults: defaults), [.fitness])
        XCTAssertTrue(defaults.bool(forKey: OrbitPersonalization.goalsAskedKey))
    }

    func testUnchangedGoalsKeepAHandTunedBar() {
        OrbitPersonalization.apply(goals: [.fitness], defaults: defaults)
        defaults.set(OrbitDock.encode([.health, .jobs]), forKey: OrbitPersonalization.dockKey)

        OrbitPersonalization.apply(goals: [.fitness], defaults: defaults)

        XCTAssertEqual(OrbitPersonalization.dock(defaults: defaults), [.health, .jobs])
    }

    func testChangedGoalsReplaceTheBar() {
        OrbitPersonalization.apply(goals: [.fitness], defaults: defaults)
        defaults.set(OrbitDock.encode([.health, .jobs]), forKey: OrbitPersonalization.dockKey)

        OrbitPersonalization.apply(goals: [.money], defaults: defaults)

        XCTAssertEqual(OrbitPersonalization.dock(defaults: defaults), [.home, .finance, .tasks])
    }

    func testSkippingGoalsKeepsTodaysBar() {
        OrbitPersonalization.apply(goals: [], defaults: defaults)
        XCTAssertEqual(OrbitPersonalization.dock(defaults: defaults), OrbitDock.standard)
    }

    func testLaunchMayAskForNotificationsUnlessSetupSkippedThem() async {
        let mayAsk = await OrbitPersonalization.mayAskForNotificationsAtLaunch(defaults: defaults)
        XCTAssertTrue(mayAsk)
    }
}
