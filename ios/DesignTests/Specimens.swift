import XCTest

@MainActor final class Specimens: XCTestCase {
  func testSharedComponents() {
    let app = XCUIApplication()
    func keep(_ label: String) {
      let s = XCTAttachment(screenshot: app.screenshot())
      s.name = label
      s.lifetime = .keepAlways
      add(s)
    }
    app.launch()
    let ingredient = app.buttons["Item 1"]
    guard ingredient.waitForExistence(timeout: 8) else {
      keep("Problem")
      return XCTFail("Row not accessible")
    }
    keep("Components")
    app.buttons["Replay stream"].tap()
    let finish = app.buttons["Finish list"]
    XCTAssertTrue(finish.waitForExistence(timeout: 3))
    let last = app.buttons["Item 3"]
    XCTAssertFalse(last.exists)
    ingredient.tap()
    XCTAssertTrue(ingredient.isSelected)
    finish.tap()
    XCTAssertTrue(last.waitForExistence(timeout: 3))
    XCTAssertTrue(ingredient.isSelected)
    XCTAssertFalse(last.isSelected)
    XCTAssertEqual(app.buttons.matching(identifier: "Item 1").count, 1)
    app.buttons["Reset"].tap()
    XCTAssertFalse(ingredient.isSelected)
    app.buttons["Undo"].tap()
    XCTAssertTrue(ingredient.isSelected)
    app.buttons["Chats"].tap()
    XCTAssertTrue(app.buttons["Chats"].isSelected)
    app.buttons["Palette"].tap()
    XCTAssertTrue(app.staticTexts["Surfaces and text"].waitForExistence(timeout: 3))
    keep("Palette")
    app.buttons["Motion"].tap()
    let expand = app.buttons["Expand"]
    XCTAssertTrue(expand.waitForExistence(timeout: 3))
    expand.tap()
    XCTAssertTrue(app.buttons["Collapse"].waitForExistence(timeout: 3))
    app.buttons["Toggle menu"].tap()
    XCTAssertTrue(app.buttons["Toggle menu"].isSelected)
    Thread.sleep(forTimeInterval: 0.5)  // Capture the settled layer.
    keep("Motion")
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
