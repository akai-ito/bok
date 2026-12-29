import XCTest

@MainActor final class CallControlsTests: XCTestCase {
  private func openCall(largeText: Bool = false) -> XCUIApplication {
    let app = XCUIApplication()
    app.launch()
    let motion = app.buttons["Motion"]
    XCTAssertTrue(motion.waitForExistence(timeout: 8))
    if largeText {
      app.buttons["Appearance"].tap()
      app.buttons["Large text"].firstMatch.tap()
    }
    motion.tap()
    let mute = app.buttons["Mute"].firstMatch
    for _ in 0..<5 where !mute.isHittable { app.swipeUp(velocity: .slow) }
    XCTAssertTrue(mute.isHittable)
    return app
  }

  func testMuteAndRouteSurviveReturningToChat() {
    continueAfterFailure = false
    let app = openCall()
    let speaker = app.buttons["Speaker"].firstMatch
    let back = app.buttons["Return to call"].firstMatch
    XCTAssertTrue(back.isHittable)
    app.buttons["Mute"].firstMatch.tap()
    XCTAssertTrue(app.buttons["Unmute"].firstMatch.isHittable)
    let originalRoute = speaker.value as? String
    speaker.tap()
    let selectedRoute = speaker.value as? String
    XCTAssertNotNil(selectedRoute)
    XCTAssertNotEqual(originalRoute, selectedRoute)
    back.tap()
    XCTAssertTrue(back.waitForNonExistence(timeout: 3))
    XCTAssertEqual(speaker.value as? String, selectedRoute)
    app.buttons["Unmute"].firstMatch.tap()
    XCTAssertTrue(app.buttons["Mute"].firstMatch.isHittable)
    app.buttons["End call"].firstMatch.tap()
    XCTAssertTrue(app.buttons["Call Bok"].firstMatch.waitForExistence(timeout: 3))
    XCTAssertFalse(app.buttons["Mute"].firstMatch.exists)
  }

  func testLargeTextKeepsEndCallReachable() {
    continueAfterFailure = false
    let app = openCall(largeText: true)
    let end = app.buttons["End call"].firstMatch
    let mute = app.buttons["Mute"].firstMatch
    XCTAssertTrue(end.isHittable)
    XCTAssertFalse(mute.frame.intersects(end.frame))
    mute.tap()
    XCTAssertTrue(app.buttons["Unmute"].firstMatch.isHittable)
    end.tap()
    XCTAssertTrue(app.buttons["Call Bok"].firstMatch.waitForExistence(timeout: 3))
  }
}
