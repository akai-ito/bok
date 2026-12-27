import XCTest

@MainActor final class Journeys: XCTestCase {
  func testDraftStaysOnHome() {
    let app = XCUIApplication()
    app.launch()
    XCTAssertTrue(app.buttons["More suggestions"].waitForExistence(timeout: 8))
    app.buttons["More suggestions"].tap()
    let prompt = app.buttons["Show a chart of 3, 5 and 8 km across three runs."]
    XCTAssertTrue(prompt.waitForExistence(timeout: 3))
    prompt.tap()
    XCTAssertTrue(app.buttons["Send"].exists)
    XCTAssertTrue(app.buttons["Temporary chat"].exists)
  }
  func testTabsAndMenu() {
    let app = XCUIApplication()
    app.launch()
    XCTAssertTrue(app.buttons["Plans"].waitForExistence(timeout: 8))
    app.buttons["Plans"].firstMatch.tap()
    XCTAssertTrue(app.buttons["Next month"].waitForExistence(timeout: 3))
    app.buttons["Next month"].tap()
    app.buttons["Menu"].tap()
    XCTAssertTrue(app.buttons["Search"].waitForExistence(timeout: 3))
  }

  func testTrainingResume() throws {
    let app = XCUIApplication()
    func openSession() {
      app.launch()
      XCTAssertTrue(app.buttons["Health"].waitForExistence(timeout: 8))
      app.buttons["Health"].firstMatch.tap()
      XCTAssertTrue(app.buttons["Log training"].waitForExistence(timeout: 4))
      app.buttons["Log training"].firstMatch.tap()
      XCTAssertTrue(app.textFields["Exercise name"].waitForExistence(timeout: 5))
    }
    openSession()
    try XCTSkipIf(app.buttons["Discard session"].exists, "Preserve an existing workout.")
    app.textFields["Exercise name"].tap()
    app.textFields["Exercise name"].typeText("Ring rows")
    app.buttons["Log set"].tap()
    XCTAssertTrue(app.staticTexts["Ring rows"].firstMatch.waitForExistence(timeout: 4))
    app.buttons["Done"].firstMatch.tap()
    app.terminate()
    openSession()
    XCTAssertTrue(app.staticTexts["Ring rows"].firstMatch.waitForExistence(timeout: 5))
    app.buttons["Discard session"].tap()
    XCTAssertFalse(app.buttons["Save training"].exists)
  }

  func testDiscoveryAndTools() {
    let app = XCUIApplication()
    app.launch()
    XCTAssertTrue(app.buttons["Tools"].waitForExistence(timeout: 8))
    app.buttons["Tools"].tap()
    XCTAssertTrue(app.buttons["Discoveries"].waitForExistence(timeout: 4))
    let tools = XCTAttachment(screenshot: app.screenshot())
    tools.name = "Tools"
    tools.lifetime = .keepAlways
    add(tools)
    app.buttons["Discoveries"].tap()
    let control = app.sliders.firstMatch
    XCTAssertTrue(control.waitForExistence(timeout: 5))
    control.adjust(toNormalizedSliderPosition: 0.45)
    let story = XCTAttachment(screenshot: app.screenshot())
    story.name = "Interactive example"
    story.lifetime = .keepAlways
    add(story)
  }

  // Paired only to the separate, fictional example database.
  func testExampleServerScreens() throws {
    let app = XCUIApplication()
    app.launch()
    func shot(_ name: String) {
      let attachment = XCTAttachment(screenshot: app.screenshot())
      attachment.name = name
      attachment.lifetime = .keepAlways
      add(attachment)
    }
    try XCTSkipUnless(app.buttons["1 to review"].waitForExistence(timeout: 8))
    app.buttons["1 to review"].tap()
    let subject = app.staticTexts["Re: Saturday printmaking"].firstMatch
    try XCTSkipUnless(subject.waitForExistence(timeout: 6))
    subject.tap()
    XCTAssertTrue(app.buttons["Review in Mail"].waitForExistence(timeout: 5))
    shot("Draft review")
    app.navigationBars.buttons.firstMatch.tap()
    XCTAssertTrue(app.buttons["Done"].waitForExistence(timeout: 4))
    app.buttons["Done"].firstMatch.tap()
    app.buttons["Tools"].firstMatch.tap()
    XCTAssertTrue(app.buttons["Server activity"].waitForExistence(timeout: 5))
    shot("Tools")
    app.buttons["Server activity"].firstMatch.tap()
    XCTAssertTrue(app.staticTexts["Model calls"].waitForExistence(timeout: 6))
    shot("Server activity")
    app.buttons["Done"].firstMatch.tap()
    app.buttons["Plans"].firstMatch.tap()
    XCTAssertTrue(app.buttons["Next month"].waitForExistence(timeout: 5))
    shot("Plans")
  }

  // Run explicitly on a paired, private test simulator.
  func testLiveReply() throws {
    let app = XCUIApplication()
    app.launch()
    XCTAssertTrue(app.buttons["Temporary chat"].waitForExistence(timeout: 8))
    app.buttons["Temporary chat"].tap()
    app.buttons["More suggestions"].tap()
    let prompt = app.buttons["Show a chart of 3, 5 and 8 km across three runs."]
    XCTAssertTrue(prompt.waitForExistence(timeout: 3))
    prompt.tap()
    XCTAssertTrue(app.buttons["Send"].waitForExistence(timeout: 4))
    app.buttons["Send"].tap()
    XCTAssertTrue(app.buttons["Toggle table"].waitForExistence(timeout: 120))
    let image = XCTAttachment(screenshot: app.screenshot())
    image.name = "Live chart"
    image.lifetime = .keepAlways
    add(image)
    app.buttons["Toggle table"].tap()
    XCTAssertTrue(app.buttons["Copy"].waitForExistence(timeout: 4))
  }
}
