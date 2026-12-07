import XCTest

/// Holds BoomBoom's Live Activity in each of its looks for a while, so pictures can be taken from outside with
/// `xcrun simctl io <id> screenshot --mask=black` (the island is drawn only with a mask). Uses the Debug build's
/// made-up song (`-BoomIslandDemo`); it checks nothing by itself, so it is skipped unless asked for:
/// `TEST_RUNNER_BOOM_ISLAND_SHOTS=1 xcodebuild test ... -only-testing:BoomBoomUITests/IslandUITests`, and
/// `TEST_RUNNER_BOOM_ISLAND_LOOK=playing|stale|long|custom` for a look other than paused.
@MainActor
final class IslandUITests: XCTestCase {
    private let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
    private let environment = ProcessInfo.processInfo.environment

    override func setUp() async throws {
        try XCTSkipUnless(environment["BOOM_ISLAND_SHOTS"] == "1", "only for pictures: set BOOM_ISLAND_SHOTS=1")
    }

    /// Compact, then open (a long press on the island), then the Lock Screen look in the pulled-down cover sheet.
    func testHoldEachLook() {
        launchDemo(activities: 1)
        XCUIDevice.shared.press(.home)
        hold("compact")
        island.press(forDuration: 1.2)
        hold("expanded")
        springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.7)).tap()
        sleep(2)
        let topLeft = springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.15, dy: 0.005))
        topLeft.press(forDuration: 0.1, thenDragTo: springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.15, dy: 0.6)))
        // Now and then iOS asks under the activity whether to go on allowing Live Activities from the app.
        let allow = springboard.buttons.matching(NSPredicate(format: "label IN %@", ["Allow", "Always Allow"])).firstMatch
        if allow.waitForExistence(timeout: 4) { allow.tap() }
        hold("lock screen")
    }

    /// A real song (needs the network), then pause from the open island on the home screen, held before and after
    /// for pictures. Only the app can change the island, so a play button after the tap means the tap ran in the app.
    /// The island's buttons are not in the accessibility tree, so the tap goes to where the play button is drawn.
    func testPauseFromTheIsland() {
        XCUIDevice.shared.press(.home)
        let app = XCUIApplication()
        app.launchArguments = ["-BoomSilent", "1", "-BoomTrace", "1", "-BoomPlay", "dQw4w9WgXcQ"]
        app.launch()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 30))
        sleep(30)
        XCUIDevice.shared.press(.home)
        island.press(forDuration: 1.2)
        hold("tap before")
        island.withOffset(CGVector(dx: 0, dy: 88)).tap()
        // The system starts a runner for the intent first, which takes over ten seconds on the simulator.
        sleep(20)
        island.press(forDuration: 1.2)
        hold("tap after")
    }

    /// Two activities at once: the island shows each in its minimal look.
    func testHoldMinimal() {
        launchDemo(activities: 2)
        XCUIDevice.shared.press(.home)
        hold("minimal")
    }

    private var island: XCUICoordinate {
        springboard.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: 201, dy: 30))
    }

    private func launchDemo(activities: Int) {
        // Closes a cover sheet left pulled down: an app launched behind it never becomes active.
        XCUIDevice.shared.press(.home)
        let app = XCUIApplication()
        app.launchArguments = ["-BoomSilent", "1", "-BoomTrace", "1", "-BoomIslandDemo", "\(activities)"]
        if let look = environment["BOOM_ISLAND_LOOK"] { app.launchArguments += ["-BoomIslandDemoLook", look] }
        app.launch()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 30))
        sleep(8)
    }

    private func hold(_ look: String) {
        print("ISLAND-LOOK \(look) \(Date().timeIntervalSince1970)")
        sleep(14)
    }
}
