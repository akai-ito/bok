import XCTest

/// Opt in only for the separate, disposable simulator and loopback store.
/// No recorded text, screen captures or live account setup.
@MainActor final class ReadingJourney: XCTestCase {
  func testReadingAnIssue() throws {
    #if targetEnvironment(simulator)
    let env = ProcessInfo.processInfo.environment
    guard let token = env["BOK_READING_TEST"], token.count >= 32 else {
      throw XCTSkip("Requires the isolated reading service")
    }
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launch()
    let library = app.buttons["Library"].firstMatch
    XCTAssertTrue(library.waitForExistence(timeout: 8))
    app.buttons["Menu"].tap()
    app.buttons["Settings"].firstMatch.tap()
    let field = app.textFields["Server URL"]
    if field.waitForExistence(timeout: 3) {
      field.tap()
      field.typeText("http://127.0.0.1:18768")
      let key = app.secureTextFields["Access key"]
      key.tap()
      key.typeText(token)
      app.buttons["Connect"].tap()
      XCTAssertTrue(field.waitForNonExistence(timeout: 10))
    } else {
      // Never operate against an unknown connection.
      XCTAssertTrue(app.staticTexts["127.0.0.1"].exists)
      app.terminate()
      app.launch()
    }
    XCTAssertTrue(library.waitForExistence(timeout: 10))
    library.tap()
    let discovery = app.buttons["Library discoveries"]
    XCTAssertTrue(discovery.waitForExistence(timeout: 5))
    discovery.tap()
    let contents = app.buttons["Discovery contents"]
    XCTAssertTrue(contents.waitForExistence(timeout: 8))
    let article = app.buttons.matching(identifier: "Open discovery").firstMatch
    XCTAssertTrue(article.waitForExistence(timeout: 8))
    article.tap()
    let chapter = app.buttons["Chapter 2"]
    XCTAssertTrue(chapter.waitForExistence(timeout: 5))
    chapter.tap()
    XCUIDevice.shared.press(.home)
    app.activate()
    XCTAssertTrue(chapter.isSelected)
    app.navigationBars.firstMatch.buttons.firstMatch.tap()
    article.tap()
    XCTAssertTrue(chapter.waitForExistence(timeout: 4))
    XCTAssertTrue(chapter.isSelected)
    let finish = app.buttons["Mark as read"].firstMatch
    for _ in 0..<9 where !finish.isHittable { app.swipeUp() }
    XCTAssertTrue(finish.isHittable)
    finish.tap()
    XCTAssertTrue(app.buttons["Undo"].waitForExistence(timeout: 6))
    app.buttons["Undo"].tap()
    XCTAssertTrue(app.buttons["Undo"].waitForNonExistence(timeout: 6))
    contents.tap()
    let read = app.buttons["Issue read"]
    if !read.isHittable { app.swipeUp() }
    XCTAssertTrue(read.waitForExistence(timeout: 4))
    read.tap()
    XCTAssertTrue(app.buttons["Back to Discoveries"].waitForExistence(timeout: 4))
    app.buttons["Back to Discoveries"].tap()
    XCTAssertTrue(article.waitForExistence(timeout: 5))
    #endif
  }
}
