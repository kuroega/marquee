import XCTest

/// Switches the player engine for one video on a real (local) AList server.
///
/// Skipped unless the runner passes a test server's account, e.g.
/// `TEST_RUNNER_MARQUEE_DEBUG_SERVER=http://127.0.0.1:5299`
/// `TEST_RUNNER_MARQUEE_DEBUG_USERNAME=admin`
/// `TEST_RUNNER_MARQUEE_DEBUG_PASSWORD=…`
/// `TEST_RUNNER_MARQUEE_DEBUG_PLAY=/bench/h264.mkv` (a Matroska file)
/// before `xcodebuild test`. The app signs in and opens the file through its
/// DEBUG launch actions.
final class PlayerEngineUITests: XCTestCase {
    private let remote = XCUIRemote.shared
    private var environment: [String: String] = [:]

    override func setUpWithError() throws {
        continueAfterFailure = false
        let env = ProcessInfo.processInfo.environment
        let keys = ["MARQUEE_DEBUG_SERVER", "MARQUEE_DEBUG_USERNAME", "MARQUEE_DEBUG_PASSWORD", "MARQUEE_DEBUG_PLAY"]
        try XCTSkipUnless(keys.allSatisfy { env[$0]?.isEmpty == false }, "needs a local AList test server")
        environment = env.filter { keys.contains($0.key) }
    }

    func testEngineChoiceIsPerVideoAndRemembered() throws {
        var app = launch()
        let engine = app.buttons["player.engine"]
        XCTAssertTrue(engine.waitForExistence(timeout: 20))
        XCTAssertEqual(engine.value as? String, "VLC", "a plain file plays on VLC by default")

        choose("mpv (MPVKit)", in: app)
        XCTAssertTrue(waitForValue("mpv", of: app.buttons["player.engine"], app: app))
        pauseForScreenshot("mpv")

        app.terminate()
        app = launch()
        XCTAssertTrue(waitForValue("mpv", of: app.buttons["player.engine"], app: app), "the choice is kept for this video")

        // AVPlayer cannot open Matroska: the failure offers the other engines.
        choose("Apple AVPlayer", in: app)
        let retryWithMPV = app.buttons["player.retry-with-mpv"]
        XCTAssertTrue(retryWithMPV.waitForExistence(timeout: 30))
        pauseForScreenshot("avplayer-failure")
        focusSpatially(retryWithMPV, in: app)
        remote.press(.select)
        XCTAssertTrue(waitForValue("mpv", of: app.buttons["player.engine"], app: app))

        choose("Automatic", in: app)
        XCTAssertTrue(waitForValue("VLC", of: app.buttons["player.engine"], app: app))
    }

    private func launch() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchEnvironment.merge(environment) { $1 }
        app.launchArguments = ["-debug-sign-in", "-debug-play", environment["MARQUEE_DEBUG_PLAY"]!]
        app.launch()
        return app
    }

    /// Opens the engine panel from the control bar and picks `title`.
    private func choose(_ title: String, in app: XCUIApplication) {
        revealChrome(app)
        let engine = app.buttons["player.engine"]
        XCTAssertTrue(engine.waitForExistence(timeout: 10))
        focusSpatially(engine, in: app)
        remote.press(.select)
        XCTAssertTrue(app.otherElements["player.engine-panel"].waitForExistence(timeout: 5))
        let row = app.buttons.matching(NSPredicate(format: "label == %@ OR label == %@", title, "✓ " + title)).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        focusSpatially(row, in: app)
        remote.press(.select)
    }

    /// Moves focus toward `element` by comparing on-screen positions.
    private func focusSpatially(_ element: XCUIElement, in app: XCUIApplication) {
        Thread.sleep(forTimeInterval: 0.5)
        for _ in 0..<20 where !element.hasFocus {
            let focused = app.descendants(matching: .any).matching(NSPredicate(format: "hasFocus == true")).firstMatch
            guard focused.exists else { remote.press(.down); Thread.sleep(forTimeInterval: 0.3); continue }
            let dy = element.frame.midY - focused.frame.midY
            let dx = element.frame.midX - focused.frame.midX
            if abs(dy) > element.frame.height / 2 {
                remote.press(dy > 0 ? .down : .up)
            } else {
                remote.press(dx > 0 ? .right : .left)
            }
            Thread.sleep(forTimeInterval: 0.3)
        }
        XCTAssertTrue(element.hasFocus, "Could not focus \(element)")
    }

    private func revealChrome(_ app: XCUIApplication) {
        if !app.buttons["player.engine"].exists || !app.buttons["player.engine"].isHittable {
            remote.press(.down)
        }
    }

    private func waitForValue(_ value: String, of element: XCUIElement, app: XCUIApplication, timeout: TimeInterval = 20) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            revealChrome(app)
            if element.exists, element.value as? String == value { return true }
            Thread.sleep(forTimeInterval: 0.5)
        }
        return false
    }

    /// Holds the screen still so it can be captured from outside the test.
    private func pauseForScreenshot(_ name: String) {
        guard let seconds = ProcessInfo.processInfo.environment["MARQUEE_SCREENSHOT_PAUSE"].flatMap(Double.init) else { return }
        print("SCREENSHOT-PAUSE \(name)")
        Thread.sleep(forTimeInterval: seconds)
    }
}
