import XCTest

@MainActor final class AnswerLabJourney: XCTestCase {
  private let app = XCUIApplication()

  override func setUp() {
    super.setUp()
    continueAfterFailure = false
  }

  private func enter() {
    app.launch()
    XCTAssertTrue(app.buttons["Library"].waitForExistence(timeout: 12))
    app.buttons["Library"].tap()
    app.buttons["Utilities"].tap()
    let lab = app.buttons["Answer Lab"]
    for _ in 0..<3 where !lab.isHittable { app.swipeUp() }
    XCTAssertTrue(lab.waitForExistence(timeout: 5))
    lab.tap()
    XCTAssertTrue(app.buttons["JSX"].waitForExistence(timeout: 8))
  }

  private func capture(_ name: String) {
    let image = XCTAttachment(screenshot: app.screenshot())
    image.name = name
    image.lifetime = .keepAlways
    add(image)
  }

  func testFilmAndBag() {
    enter()
    XCTAssertTrue(app.staticTexts["7 seconds"].waitForExistence(timeout: 5))
    capture("OpenUI shots")
    app.buttons["JSX"].tap()
    XCTAssertTrue(app.staticTexts["7 s"].firstMatch.waitForExistence(timeout: 8))
    capture("JSX shots")
    let first = app.sliders.firstMatch
    XCTAssertTrue(first.waitForExistence(timeout: 5))
    first.adjust(toNormalizedSliderPosition: 0.75)
    XCTAssertTrue(app.staticTexts["7 s"].firstMatch.waitForNonExistence(timeout: 5))
    capture("JSX adjusted")
    app.buttons["OpenUI"].tap()
    XCTAssertTrue(app.staticTexts["7 seconds"].waitForExistence(timeout: 4))
    app.buttons["Example Camera bag"].tap()
    let camera = app.descendants(matching: .any)["Camera · 510 g"].firstMatch
    XCTAssertTrue(camera.waitForExistence(timeout: 4))
    camera.tap()
    XCTAssertTrue(app.staticTexts["490 g left"].waitForExistence(timeout: 4))
    capture("OpenUI packed")
    app.buttons["JSX"].tap()
    XCTAssertTrue(app.staticTexts["1000 g"].waitForExistence(timeout: 8))
    let battery = app.buttons["Battery · 60 g"]
    for _ in 0..<2 where !battery.isHittable { app.swipeUp() }
    battery.tap()
    XCTAssertTrue(app.staticTexts["940 g"].waitForExistence(timeout: 5))
    capture("JSX packed")
    app.buttons["OpenUI"].tap()
    XCTAssertTrue(app.staticTexts["490 g left"].waitForExistence(timeout: 4))
    app.buttons["JSX"].tap()
    XCTAssertTrue(app.staticTexts["940 g"].waitForExistence(timeout: 4))
  }

  func testSunAndReset() {
    enter()
    app.buttons["Example Sun & shadow"].tap()
    XCTAssertTrue(app.staticTexts["3.46 m"].firstMatch.waitForExistence(timeout: 5))
    capture("OpenUI sun")
    app.buttons["JSX"].tap()
    XCTAssertTrue(app.staticTexts["3.46 m"].firstMatch.waitForExistence(timeout: 8))
    capture("JSX sun")
    app.sliders.firstMatch.adjust(toNormalizedSliderPosition: 0.8)
    XCTAssertTrue(app.staticTexts["3.46 m"].firstMatch.waitForNonExistence(timeout: 5))
    capture("JSX sun adjusted")
    app.buttons["Comparison options"].tap()
    app.buttons["Reset both answers"].tap()
    XCTAssertTrue(app.staticTexts["3.46 m"].firstMatch.waitForExistence(timeout: 8))
    app.buttons["Comparison options"].tap()
    app.buttons["Qwen"].tap()
    XCTAssertTrue(app.staticTexts["Recorded · Qwen"].waitForExistence(timeout: 4))
    capture("Qwen JSX")
    app.buttons["OpenUI"].tap()
    XCTAssertTrue(app.staticTexts["Recorded · Qwen"].waitForExistence(timeout: 4))
    let invalid = app.staticTexts.matching(
      NSPredicate(format: "label BEGINSWITH %@", "OpenUI couldn’t finish")
    ).firstMatch
    XCTAssertTrue(invalid.waitForExistence(timeout: 5))
    XCTAssertFalse(app.staticTexts["0 m"].exists)
    capture("Qwen OpenUI")
  }
}
