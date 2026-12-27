import XCTest

@MainActor final class Specimens: XCTestCase {
  func testHealthChart() {
    let app = XCUIApplication()
    app.launch()
    let tab = app.buttons["Health"]
    XCTAssertTrue(tab.waitForExistence(timeout: 8))
    tab.tap()
    let chart = app.descendants(matching: .any)["Sleep and training"].firstMatch
    XCTAssertTrue(chart.waitForExistence(timeout: 5))
    let comparison = app.descendants(matching: .any).matching(
      NSPredicate(format: "label BEGINSWITH 'Average sleep,' AND label CONTAINS ' versus '")
    ).firstMatch
    XCTAssertTrue(comparison.exists)
    let overview = XCTAttachment(screenshot: app.screenshot())
    overview.name = "Overview"
    overview.lifetime = .keepAlways
    add(overview)
    let before = chart.value as? String
    let point = chart.coordinate(withNormalizedOffset: CGVector(dx: 0.25, dy: 0.3))
    point.press(forDuration: 0.15, thenDragTo: chart.coordinate(withNormalizedOffset: CGVector(dx: 0.65, dy: 0.32)))
    XCTAssertNotEqual(chart.value as? String, before)
    chart.coordinate(withNormalizedOffset: CGVector(dx: 0.65, dy: 0.32)).tap()
    XCTAssertEqual(chart.value as? String, before)
    point.tap()
    XCTAssertNotEqual(chart.value as? String, before)
    point.tap()
    XCTAssertEqual(chart.value as? String, before)
    app.buttons["7 days"].firstMatch.tap()
    XCTAssertFalse(app.staticTexts["Core"].exists)
    XCTAssertFalse(comparison.exists)
    let mindfulDays = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Meditation at '"))
    XCTAssertEqual(mindfulDays.count, 5)
    let weekly = XCTAttachment(screenshot: app.screenshot())
    weekly.name = "Week"
    weekly.lifetime = .keepAlways
    add(weekly)
    let meditation = app.buttons["Meditation history"].firstMatch
    XCTAssertTrue(meditation.waitForExistence(timeout: 4))
    meditation.tap()
    XCTAssertTrue(app.navigationBars["Meditation"].waitForExistence(timeout: 4))
    XCTAssertTrue(app.staticTexts["55 min · 5 days"].waitForExistence(timeout: 3))
    let sessions = XCTAttachment(screenshot: app.screenshot())
    sessions.name = "Meditation"
    sessions.lifetime = .keepAlways
    add(sessions)
    app.buttons["Done"].firstMatch.tap()
    let day = app.buttons.matching(NSPredicate(format: "label CONTAINS ', ' AND label CONTAINS ' sleep,'")).firstMatch
    XCTAssertTrue(day.waitForExistence(timeout: 3))
    day.tap()
    XCTAssertTrue(day.isSelected)
    XCTAssertTrue(app.staticTexts["Sleep stages"].waitForExistence(timeout: 3))
    day.tap()
    XCTAssertFalse(day.isSelected)
    let mixed = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Running at ' AND label CONTAINS 'Strength at '")).firstMatch
    XCTAssertTrue(mixed.waitForExistence(timeout: 3))
    XCTAssertFalse(app.staticTexts["4.7 km"].exists)
    mixed.tap()
    XCTAssertTrue(app.staticTexts["4.7 km"].waitForExistence(timeout: 3))
    XCTAssertTrue(mixed.label.contains("Meditation at "))
    XCTAssertTrue(app.staticTexts["Meditation"].firstMatch.exists)
    XCTAssertTrue(mixed.isSelected)
    let workouts = XCTAttachment(screenshot: app.screenshot())
    workouts.name = "Workouts"
    workouts.lifetime = .keepAlways
    add(workouts)
    mixed.tap()
    XCTAssertFalse(mixed.isSelected)
    for (range, back) in [("90 days", "All weeks"), ("Year", "All months")] {
      app.buttons[range].firstMatch.tap()
      let row = app.buttons["Open period"].firstMatch
      XCTAssertTrue(row.waitForExistence(timeout: 4))
      XCTAssertTrue(comparison.exists)
      let image = XCTAttachment(screenshot: app.screenshot())
      image.name = range
      image.lifetime = .keepAlways
      add(image)
      row.tap()
      XCTAssertTrue(app.buttons[back].waitForExistence(timeout: 4))
      XCTAssertFalse(row.exists)
      app.buttons[back].tap()
      XCTAssertTrue(row.waitForExistence(timeout: 4))
    }
    app.buttons["4 weeks"].firstMatch.tap()
    let steps = app.switches["Show steps on chart"].firstMatch
    steps.tap()
    XCTAssertTrue(app.descendants(matching: .any)["Sleep, training and steps"].firstMatch.waitForExistence(timeout: 3))
    let readings = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'All readings'")).firstMatch
    for _ in 0..<3 where !readings.isHittable { app.swipeUp() }
    XCTAssertTrue(readings.waitForExistence(timeout: 3))
    readings.tap()
    XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label ENDSWITH ' bpm'")).firstMatch.waitForExistence(timeout: 3))
    readings.tap()
    XCTAssertTrue(readings.waitForExistence(timeout: 3))
    let trend = XCTAttachment(screenshot: app.screenshot())
    trend.name = "Trend"
    trend.lifetime = .keepAlways
    add(trend)
    app.swipeDown()
    app.buttons["Appearance"].tap()
    app.buttons["Large text"].firstMatch.tap()
    app.buttons["Health"].firstMatch.tap()
    app.swipeUp()
    let large = XCTAttachment(screenshot: app.screenshot())
    large.name = "Large"
    large.lifetime = .keepAlways
    add(large)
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
