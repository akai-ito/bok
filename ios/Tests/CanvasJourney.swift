import XCTest

@MainActor final class CanvasJourney: XCTestCase {
  private let app = XCUIApplication()
  func testStudies() {
    continueAfterFailure = false
    app.launchArguments = ["-answer-studies"]
    app.launch()
    XCTAssertTrue(app.staticTexts["Up to the ridge"].waitForExistence(timeout: 12))
    let readout = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "72 min"))
    XCTAssertTrue(readout.firstMatch.waitForExistence(timeout: 4))
    let slider = app.sliders.firstMatch
    slider.adjust(toNormalizedSliderPosition: 0.8)
    let changed = slider.value as? String
    let ridge = XCTAttachment(screenshot: app.screenshot())
    ridge.name = "Ridge"
    ridge.lifetime = .keepAlways
    add(ridge)
    app.buttons["Camera bag"].firstMatch.tap()
    let battery = app.buttons["Battery · 60 g"]
    if !battery.isHittable { app.swipeUp() }
    battery.tap()
    XCTAssertTrue(app.staticTexts["940 g"].firstMatch.waitForExistence(timeout: 5))
    app.buttons["Ridgeline"].tap()
    XCTAssertTrue(slider.waitForExistence(timeout: 5))
    XCTAssertEqual(slider.value as? String, changed)
    for choice in ["Cut list", "A day out", "Numbers", "Light", "Field notes"] {
      let button = app.buttons[choice].firstMatch
      if !button.isHittable { app.buttons["Ridgeline"].firstMatch.swipeLeft() }
      button.tap()
      let target = [
        "Cut list": "Shot notes", "A day out": "A morning in Paris",
        "Numbers": "Six weeks of running", "Light": "Light and shadow",
        "Field notes": "In the margins",
      ][choice]!
      XCTAssertTrue(app.staticTexts[target].firstMatch.waitForExistence(timeout: 8))
      if choice == "A day out" {
        let expand = app.buttons["Expand map"]
        if !expand.isHittable { app.swipeUp() }
        expand.tap()
        let maps = app.buttons["Maps"]
        XCTAssertTrue(maps.waitForExistence(timeout: 5))
        app.swipeRight()
        app.navigationBars["Jardin du Luxembourg"].buttons["Done"].tap()
        XCTAssertTrue(expand.waitForExistence(timeout: 5))
      }
      let shot = XCTAttachment(screenshot: app.screenshot())
      shot.name = choice
      shot.lifetime = .keepAlways
      add(shot)
    }
  }
}
