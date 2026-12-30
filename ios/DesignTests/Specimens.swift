import XCTest

@MainActor final class Specimens: XCTestCase {
  func testHealthChart() {
    let app = XCUIApplication()
    app.launch()
    let tab = app.buttons["Health"]
    XCTAssertTrue(tab.waitForExistence(timeout: 8))
    tab.tap()
    func screenshot(_ title: String) {
      let image = XCTAttachment(screenshot: app.screenshot())
      image.name = title
      image.lifetime = .keepAlways
      add(image)
    }
    func reveal(_ element: XCUIElement) {
      for _ in 0..<6 where !element.isHittable { app.swipeUp(velocity: .slow) }
      XCTAssertTrue(element.isHittable)
    }
    let paired = app.buttons.matching(
      NSPredicate(format: "label CONTAINS 'Running at ' AND label CONTAINS 'Strength at '")
    ).firstMatch
    XCTAssertTrue(paired.waitForExistence(timeout: 5))
    XCTAssertTrue(paired.isSelected)
    screenshot("Month")
    app.buttons["Week"].firstMatch.tap()
    XCTAssertTrue(paired.waitForExistence(timeout: 4))
    XCTAssertTrue(paired.isSelected)
    screenshot("Week")
    app.buttons["Training history"].firstMatch.tap()
    XCTAssertTrue(app.navigationBars["Training"].waitForExistence(timeout: 4))
    let strength = app.buttons["History Strength"].firstMatch
    XCTAssertTrue(strength.waitForExistence(timeout: 4))
    strength.tap()
    XCTAssertTrue(app.staticTexts["Heart rate zones"].waitForExistence(timeout: 4))
    screenshot("Zones")
    app.navigationBars.buttons["Training"].firstMatch.tap()
    app.buttons["Done"].firstMatch.tap()
    XCTAssertTrue(paired.waitForExistence(timeout: 4))
    XCTAssertTrue(paired.isSelected)
    app.buttons["Meditation history"].firstMatch.tap()
    XCTAssertTrue(app.navigationBars["Meditation"].waitForExistence(timeout: 4))
    app.buttons["Done"].firstMatch.tap()
    app.buttons["Sleep history"].firstMatch.tap()
    XCTAssertTrue(app.staticTexts["Time asleep by wake date"].waitForExistence(timeout: 4))
    screenshot("Sleep")
    app.buttons["Sleep day 27"].firstMatch.tap()
    let sessions = app.descendants(matching: .any).matching(identifier: "Sleep session")
    XCTAssertTrue(sessions.firstMatch.waitForExistence(timeout: 4))
    XCTAssertEqual(sessions.count, 2)
    XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS '7h 30m'")).firstMatch.exists)
    screenshot("TwoSessions")
    app.navigationBars.buttons["Sleep"].firstMatch.tap()
    app.buttons["Sleep day 26"].firstMatch.tap()
    XCTAssertTrue(app.staticTexts["Sleep stages"].waitForExistence(timeout: 4))
    XCTAssertFalse(sessions.firstMatch.exists)
    screenshot("OneSession")
    app.navigationBars.buttons["Sleep"].firstMatch.tap()
    app.buttons["Sleep day 28"].firstMatch.tap()
    XCTAssertTrue(app.buttons["Add sleep"].waitForExistence(timeout: 4))
    app.buttons["Done"].firstMatch.tap()
    for name in ["Quarter", "Year"] {
      app.buttons[name].firstMatch.tap()
      let button = app.buttons["Open month"].firstMatch
      XCTAssertTrue(button.waitForExistence(timeout: 4))
      screenshot(name)
      button.tap()
      XCTAssertTrue(app.buttons["Month"].firstMatch.isSelected)
    }
    let fail = app.buttons["Simulate timeout"]
    reveal(fail)
    fail.tap()
    for _ in 0..<5 where !app.buttons["Retry"].isHittable { app.swipeDown() }
    XCTAssertTrue(app.buttons["Retry"].waitForExistence(timeout: 4))
    XCTAssertTrue(paired.exists)
    app.buttons["Retry"].tap()
    XCTAssertTrue(app.buttons["Retry"].waitForNonExistence(timeout: 4))
    app.buttons["Appearance"].tap()
    app.buttons["Large text"].firstMatch.tap()
    screenshot("Large")
  }

  func testNativeAnswers() {
    let app = XCUIApplication()
    app.launch()
    let answers = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Interactive answers")).firstMatch
    XCTAssertTrue(answers.waitForExistence(timeout: 8))
    answers.tap()
    XCTAssertTrue(app.staticTexts["Up to the ridge"].waitForExistence(timeout: 6))
    app.buttons["Camera bag"].tap()
    let battery = app.buttons["Battery · 60 g"]
    if !battery.isHittable { app.swipeUp() }
    battery.tap()
    XCTAssertTrue(app.staticTexts["940 g"].waitForExistence(timeout: 5))
    XCTAssertEqual(battery.value as? String, "Checked")
  }

  func testSharedComponents() {
    let app = XCUIApplication()
    func keep(_ label: String) {
      let s = XCTAttachment(screenshot: app.screenshot())
      s.name = label
      s.lifetime = .keepAlways
      add(s)
    }
    app.launch()
    XCTAssertTrue(app.buttons["Palette"].waitForExistence(timeout: 8))
    keep("Components")
    for _ in 0..<5 where !app.buttons["Scope Chats"].isHittable { app.swipeUp() }
    app.buttons["Scope Chats"].tap()
    XCTAssertTrue(app.buttons["Scope Chats"].isSelected)
    app.buttons["Palette"].tap()
    XCTAssertTrue(app.staticTexts["Surfaces and text"].waitForExistence(timeout: 3))
    keep("Palette")
    app.buttons["Motion"].tap()
    let effort = app.descendants(matching: .any)["Response effort preview"].firstMatch
    XCTAssertTrue(effort.waitForExistence(timeout: 3))
    let start = effort.coordinate(withNormalizedOffset: CGVector(dx: 0.78, dy: 0.52))
    let end = start.withOffset(CGVector(dx: 14, dy: 65))
    start.press(forDuration: 0.1, thenDragTo: end)
    XCTAssertEqual(effort.value as? String, "Medium", "Scrolling shouldn’t change effort")
    let expand = app.buttons["Expand"]
    XCTAssertTrue(expand.waitForExistence(timeout: 3))
    expand.tap()
    XCTAssertTrue(app.buttons["Collapse"].waitForExistence(timeout: 3))
    app.buttons["Toggle menu"].tap()
    XCTAssertTrue(app.buttons["Toggle menu"].isSelected)
    Thread.sleep(forTimeInterval: 0.5)  // Capture the settled layer.
    keep("Motion")
    app.buttons["Toggle menu"].tap()
    XCTAssertFalse(app.buttons["Toggle menu"].isSelected)
    app.buttons["Collapse"].tap()
    XCTAssertTrue(expand.waitForExistence(timeout: 3))
    app.buttons["Appearance"].tap()
    app.buttons["Reduce motion"].tap()
    expand.tap()
    XCTAssertTrue(app.buttons["Collapse"].waitForExistence(timeout: 3))
    app.buttons["Components"].tap()
    app.buttons["Appearance"].tap()
    app.buttons["Large text"].tap()
    keep("Large")
  }
}
