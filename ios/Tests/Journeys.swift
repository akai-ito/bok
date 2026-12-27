import XCTest

@MainActor final class Journeys: XCTestCase {
  func testFeedbackLab() {
    let app = XCUIApplication()
    app.launch()
    XCTAssertTrue(app.buttons["Library"].waitForExistence(timeout: 8))
    app.buttons["Menu"].tap()
    let lab = app.buttons["Design Lab"]
    XCTAssertTrue(lab.waitForExistence(timeout: 4))
    lab.tap()
    let row = app.buttons["Item 1"]
    XCTAssertTrue(row.waitForExistence(timeout: 4))
    row.tap()
    XCTAssertTrue(row.isSelected)
    row.tap()
    XCTAssertFalse(row.isSelected)
    app.buttons["Scope Saved"].tap()
    XCTAssertTrue(app.buttons["Scope Saved"].isSelected)
    app.buttons["Motion"].tap()
    let effort = app.descendants(matching: .any)["Response effort preview"].firstMatch
    XCTAssertTrue(effort.waitForExistence(timeout: 4))
    let start = effort.coordinate(withNormalizedOffset: CGVector(dx: 0.32, dy: 0.52))
    let end = effort.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.52))
    start.press(forDuration: 0.15, thenDragTo: end)
    XCTAssertEqual(effort.value as? String, "Extra high")
    let view = XCTAttachment(screenshot: app.screenshot())
    view.name = "Feedback"
    view.lifetime = .keepAlways
    add(view)
    app.swipeUp()
    for example in ["Check", "Uncheck", "Selection", "Send", "Log set", "Success"] {
      let button = app.buttons[example]
      XCTAssertTrue(button.waitForExistence(timeout: 3))
      button.tap()
    }
    app.buttons["Close Design Lab"].tap()
    XCTAssertTrue(lab.waitForExistence(timeout: 3))
  }

  func testAnswerModesKeepDraft() {
    let app = XCUIApplication()
    app.launch()
    let composer = app.descendants(matching: .any)["Composer"].firstMatch
    XCTAssertTrue(composer.waitForExistence(timeout: 8))
    composer.tap()
    composer.typeText("Keep this question")
    let model = app.buttons["Model"]
    XCTAssertTrue(model.waitForExistence(timeout: 3))
    model.tap()
    let codex = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Codex'")).firstMatch
    XCTAssertTrue(codex.waitForExistence(timeout: 3))
    XCTAssertFalse(app.buttons["Web search"].exists)
    codex.tap()
    XCTAssertEqual(composer.value as? String, "Keep this question")
    XCTAssertTrue(app.keyboards.firstMatch.exists)
  }

  func testDraftStaysOnHome() {
    let app = XCUIApplication()
    app.launch()
    XCTAssertTrue(app.buttons["More suggestions"].waitForExistence(timeout: 8))
    app.buttons["More suggestions"].tap()
    let prompt = app.buttons["Suggestion ridge"]
    XCTAssertTrue(prompt.waitForExistence(timeout: 3))
    prompt.tap()
    XCTAssertTrue(app.buttons["Send"].exists)
    XCTAssertTrue(app.buttons["Temporary chat"].exists)
    let field = app.descendants(matching: .any)["Composer"].firstMatch
    XCTAssertTrue((field.value as? String)?.contains("ridge") == true)
    app.buttons["Discard suggestion"].tap()
    XCTAssertTrue(app.buttons["Suggestion tart"].waitForExistence(timeout: 3))
    XCTAssertFalse(app.buttons["Send"].exists)
    app.buttons["Collapse"].tap()
    field.tap()
    field.typeText("Keep this draft")
    app.buttons["Hide keyboard"].tap()
    app.buttons["More suggestions"].tap()
    app.buttons["Suggestion sound"].tap()
    XCTAssertTrue(app.buttons["Discard suggestion"].waitForExistence(timeout: 3))
    app.buttons["Temporary chat"].tap()
    XCTAssertEqual(app.buttons["Temporary chat"].value as? String, "On")
    app.buttons["Discard suggestion"].tap()
    XCTAssertTrue(app.buttons["Suggestion tart"].waitForExistence(timeout: 3))
    XCTAssertEqual(field.value as? String, "Keep this draft")
    XCTAssertEqual(app.buttons["Temporary chat"].value as? String, "Off")
    app.buttons["Temporary chat"].tap()
    app.buttons["Suggestion tart"].tap()
    app.buttons["Temporary chat"].tap()
    app.buttons["Discard suggestion"].tap()
    XCTAssertEqual(field.value as? String, "Keep this draft")
    XCTAssertEqual(app.buttons["Temporary chat"].value as? String, "On")
  }
  func testComposeAndRestore() {
    let app = XCUIApplication()
    app.launch()
    let field = app.descendants(matching: .any)["Composer"].firstMatch
    guard field.waitForExistence(timeout: 6) else { return XCTFail("Composer unavailable") }
    XCTAssertFalse(app.buttons["Temporary chat"].exists)
    field.tap()
    XCTAssertTrue(app.buttons["Daily quote"].waitForExistence(timeout: 3))
    XCTAssertTrue(app.buttons["More suggestions"].exists)
    XCTAssertTrue(app.buttons["Temporary chat"].exists)
    XCTAssertTrue(app.buttons["Model"].waitForExistence(timeout: 3))
    field.typeText("## Edits\n- Trim the opening\n- Cut to the train\n- Fade\n- End")
    XCTAssertTrue(app.buttons["Expand editor"].waitForExistence(timeout: 4))
    XCTAssertFalse(app.buttons["More suggestions"].exists)
    XCTAssertFalse(app.buttons["Daily quote"].exists)
    app.buttons["Hide keyboard"].tap()
    app.buttons["Plans"].tap()
    app.buttons["Done"].firstMatch.tap()
    app.buttons["Health"].firstMatch.tap()
    app.buttons["Home"].tap()
    XCTAssertTrue((field.value as? String)?.contains("Trim the opening") == true)
    app.buttons["Temporary chat"].tap()
    XCTAssertTrue(app.buttons["Send"].exists)
    XCTAssertTrue((field.value as? String)?.contains("Trim the opening") == true)
    app.buttons["Temporary chat"].tap()
    XCTAssertTrue((field.value as? String)?.contains("Trim the opening") == true)
    let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.02, dy: 0.35))
    start.press(
      forDuration: 0.08,
      thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.8, dy: 0.36)))
    XCTAssertTrue(app.buttons["Search"].waitForExistence(timeout: 4))
    app.swipeLeft()
    XCTAssertTrue(app.buttons["Menu"].waitForExistence(timeout: 3))
  }
  func testTabsAndMenu() {
    let app = XCUIApplication()
    app.launch()
    XCTAssertTrue(app.buttons["Plans"].waitForExistence(timeout: 8))
    app.buttons["Plans"].firstMatch.tap()
    XCTAssertTrue(app.navigationBars["Upcoming"].waitForExistence(timeout: 4))
    app.buttons["Done"].firstMatch.tap()
    app.buttons["Health"].firstMatch.tap()
    XCTAssertTrue(app.buttons["4 weeks"].waitForExistence(timeout: 4))
    XCTAssertTrue(app.buttons["7 days"].firstMatch.isSelected)
    app.buttons["4 weeks"].firstMatch.tap()
    XCTAssertTrue(app.buttons["4 weeks"].firstMatch.isSelected)
    app.buttons["Menu"].tap()
    XCTAssertTrue(app.buttons["Search"].waitForExistence(timeout: 3))
  }

  func testHealthSettings() {
    let app = XCUIApplication()
    app.launch()
    XCTAssertTrue(app.buttons["Health"].waitForExistence(timeout: 8))
    app.buttons["Health"].firstMatch.tap()
    XCTAssertTrue(app.buttons["4 weeks"].waitForExistence(timeout: 4))
    XCTAssertFalse(app.switches["Show steps on chart"].exists)
    XCTAssertFalse(app.buttons["Use Apple Health"].exists)
    app.buttons["Menu"].tap()
    let settings = app.buttons["Settings"].firstMatch
    if !settings.isHittable { app.swipeUp() }
    settings.tap()
    let link = app.buttons["Health & workouts"].firstMatch
    XCTAssertTrue(link.waitForExistence(timeout: 4))
    link.tap()
    XCTAssertTrue(app.switches["Use Apple Health"].waitForExistence(timeout: 4))
    let steps = app.switches["Show steps on chart"].firstMatch
    let before = steps.value as? String
    steps.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5)).tap()
    XCTAssertNotEqual(steps.value as? String, before)
    steps.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5)).tap()
    XCTAssertEqual(steps.value as? String, before)
  }

  func testTrainingResume() throws {
    let app = XCUIApplication()
    func openSession() throws {
      app.launch()
      XCTAssertTrue(app.buttons["Health"].waitForExistence(timeout: 8))
      app.buttons["Health"].firstMatch.tap()
      XCTAssertTrue(app.buttons["Log training"].waitForExistence(timeout: 4))
    }
    try openSession()
    try XCTSkipIf(app.buttons["Resume training"].exists, "Preserve an existing workout.")
    app.buttons["Log training"].firstMatch.tap()
    XCTAssertTrue(app.buttons["Add exercise"].waitForExistence(timeout: 5))
    XCTAssertFalse(app.buttons["Push-ups, round 1"].exists)
    app.buttons["Add exercise"].tap()
    let field = app.textFields["Exercise name"]
    XCTAssertTrue(field.waitForExistence(timeout: 4))
    field.tap()
    field.typeText("Step overs")
    app.buttons["Add"].firstMatch.tap()
    let custom = app.buttons["Step overs"].firstMatch
    XCTAssertTrue(custom.waitForExistence(timeout: 3))
    XCTAssertTrue(custom.isSelected)
    custom.tap()
    app.buttons["Push-ups"].firstMatch.tap()
    app.buttons["Done"].firstMatch.tap()
    XCTAssertTrue(app.buttons["Push-ups, round 1"].waitForExistence(timeout: 5))
    XCTAssertFalse(app.buttons["Step overs, round 1"].exists)
    if app.buttons["Save routine"].exists { app.buttons["Save routine"].tap() }
    app.buttons["Push-ups, round 1"].tap()
    app.buttons["One more"].tap()
    app.buttons["Log set"].tap()
    app.buttons["Finish round 1"].tap()
    for i in 1...3 {
      if i > 1 { app.buttons["Finish round \(i)"].tap() }
      app.buttons["Copy round \(i) into round \(i+1)"].tap()
    }
    let fourth = app.buttons["Push-ups, round 4"]
    XCTAssertTrue(fourth.waitForExistence(timeout: 3))
    XCTAssertEqual(fourth.value as? String, "11")
    let grid = app.scrollViews["Workout rounds"].firstMatch
    grid.swipeRight()
    let first = app.buttons["Push-ups, round 1"]
    XCTAssertTrue(first.wait(for: \.isHittable, toEqual: true, timeout: 4))
    first.tap()
    app.buttons["One more"].tap()
    app.buttons["Save changes"].tap()
    XCTAssertEqual(first.value as? String, "12")
    grid.swipeLeft()
    XCTAssertTrue(fourth.wait(for: \.isHittable, toEqual: true, timeout: 4))
    XCTAssertEqual(fourth.value as? String, "11")
    app.buttons["Done"].firstMatch.tap()
    app.terminate()
    try openSession()
    app.buttons["Log training"].firstMatch.tap()
    let value = app.buttons["Push-ups, round 2"]
    XCTAssertTrue(value.waitForExistence(timeout: 5))
    XCTAssertEqual(value.value as? String, "11")
    app.buttons["Discard session"].tap()
    app.buttons["Discard"].firstMatch.tap()
    XCTAssertTrue(app.buttons["Log training"].waitForExistence(timeout: 4))
    app.terminate()
    try openSession()
    app.buttons["Log training"].firstMatch.tap()
    XCTAssertTrue(app.buttons["Add exercise"].waitForExistence(timeout: 4))
    XCTAssertFalse(app.buttons["Push-ups, round 1"].exists)
    app.buttons["Add exercise"].tap()
    XCTAssertTrue(custom.waitForExistence(timeout: 3))
    XCTAssertFalse(custom.isSelected)
    app.buttons["Done"].firstMatch.tap()
    app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Use saved routine'")).firstMatch.tap()
    XCTAssertEqual(app.buttons["Push-ups, round 1"].value as? String, "Empty")
    app.buttons["Discard session"].tap()
    app.buttons["Discard"].firstMatch.tap()
  }

  func testLibraryShortcuts() {
    let app = XCUIApplication()
    app.launchArguments = ["-practice", #""liminal\noblique\n""#]
    app.launch()
    XCTAssertTrue(app.buttons["Library"].waitForExistence(timeout: 8))
    app.buttons["Library"].tap()
    XCTAssertTrue(app.buttons["Saved"].waitForExistence(timeout: 4))
    XCTAssertTrue(app.buttons["Saved"].isSelected)
    XCTAssertTrue(app.buttons["Mail"].exists)
    XCTAssertTrue(app.buttons["Messages"].exists)
    let practice = app.buttons["Word practice"].firstMatch
    let expected = practice.value as? String == "liminal" ? "oblique" : "liminal"
    app.buttons["Next word"].firstMatch.tap()
    XCTAssertEqual(practice.value as? String, expected)
    practice.tap()
    XCTAssertTrue(app.staticTexts[expected].waitForExistence(timeout: 4))
    app.buttons["Done"].firstMatch.tap()
    app.buttons["Messages"].firstMatch.tap()
    XCTAssertTrue(app.navigationBars["Messages"].waitForExistence(timeout: 4))
    app.buttons["Done"].firstMatch.tap()
    app.buttons["Mail"].firstMatch.tap()
    XCTAssertTrue(app.navigationBars["Mail"].waitForExistence(timeout: 4))
  }

  func testDiscoveryAndTools() {
    let app = XCUIApplication()
    app.launch()
    XCTAssertTrue(app.buttons["Library"].waitForExistence(timeout: 8))
    app.buttons["Library"].tap()
    XCTAssertTrue(app.buttons["Discoveries"].waitForExistence(timeout: 4))
    let library = XCTAttachment(screenshot: app.screenshot())
    library.name = "Library"
    library.lifetime = .keepAlways
    add(library)
    app.buttons["Discoveries"].tap()
    app.buttons["All discoveries"].tap()
    XCTAssertTrue(app.buttons["The last train home"].waitForExistence(timeout: 5))
    app.buttons["The last train home"].tap()
    let control = app.sliders.firstMatch
    XCTAssertTrue(control.waitForExistence(timeout: 5))
    control.adjust(toNormalizedSliderPosition: 0.45)
    let story = XCTAttachment(screenshot: app.screenshot())
    story.name = "Interactive example"
    story.lifetime = .keepAlways
    add(story)
  }

  // A paired example account with Terra and Luna. No model turn is submitted.
  func testModelPicker() {
    let app = XCUIApplication()
    app.launch()
    let composer = app.descendants(matching: .any)["Composer"].firstMatch
    XCTAssertTrue(composer.waitForExistence(timeout: 8))
    composer.tap()
    composer.typeText("A question to keep")
    let modes = app.buttons["Model"].firstMatch
    func pick(_ prefix: String) throws {
      let item = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", prefix)).firstMatch
      guard item.waitForExistence(timeout: 4) else {
        XCTFail("Missing " + prefix)
        throw CocoaError(.coderValueNotFound)
      }
      item.tap()
    }
    do {
      XCTAssertTrue((modes.value as? String)?.contains("Terra") == true)
      modes.tap()
      try pick("Reasoning effort")
      try pick("Ultra")
      XCTAssertTrue((modes.value as? String)?.contains("Ultra") == true)
      modes.tap()
      try pick("Model")
      try pick("GPT-6 Luna")
      XCTAssertTrue((modes.value as? String)?.contains("Luna") == true)
      XCTAssertFalse((modes.value as? String)?.contains("Ultra") == true)
      modes.tap()
      try pick("Reasoning effort")
      XCTAssertFalse(app.buttons["Ultra"].exists)
      try pick("High")
      XCTAssertEqual(composer.value as? String, "A question to keep")
      XCTAssertTrue(app.keyboards.firstMatch.exists)
    } catch { return }
  }

  // Opt in only on the isolated example store. Simulate returning after a lost acknowledgement.
  func testPendingMailArchive() {
    let app = XCUIApplication()
    app.launchArguments += ["-mail.pendingArchive.reply", "YES"]
    app.launch()
    guard app.buttons["1 to review"].waitForExistence(timeout: 8) else {
      return XCTFail("Expected a fresh example store.")
    }
    app.buttons["1 to review"].tap()
    let subject = app.staticTexts["Re: Saturday printmaking"].firstMatch
    guard subject.waitForExistence(timeout: 5) else { return XCTFail("Missing example draft.") }
    subject.tap()
    let retry = app.buttons["Retry archive"]
    guard retry.waitForExistence(timeout: 5) else { return XCTFail("Expected archive-only state.") }
    XCTAssertFalse(app.buttons["Review in Mail"].exists)
    XCTAssertFalse(app.buttons["Dismiss draft"].exists)
    retry.tap()
    XCTAssertTrue(retry.waitForNonExistence(timeout: 5))
    XCTAssertTrue(subject.waitForNonExistence(timeout: 5))
    app.terminate()
    app.launchArguments = []
    app.launch()
    XCTAssertTrue(app.buttons["Library"].waitForExistence(timeout: 6))
    XCTAssertFalse(app.buttons["1 to review"].waitForExistence(timeout: 2))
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
    guard app.buttons["1 to review"].waitForExistence(timeout: 8) else {
      return XCTFail("Expected the paired, isolated example server and one pending draft.")
    }
    shot("Home")
    app.buttons["1 to review"].tap()
    let subject = app.staticTexts["Re: Saturday printmaking"].firstMatch
    guard subject.waitForExistence(timeout: 6) else {
      return XCTFail("The example draft did not load.")
    }
    subject.tap()
    XCTAssertTrue(app.buttons["Review in Mail"].waitForExistence(timeout: 5))
    shot("Draft review")
    app.navigationBars.buttons.firstMatch.tap()
    XCTAssertTrue(app.buttons["Done"].waitForExistence(timeout: 4))
    app.buttons["Done"].firstMatch.tap()
    app.buttons["Library"].firstMatch.tap()
    XCTAssertTrue(app.buttons["All saved"].waitForExistence(timeout: 5))
    shot("Library")
    app.buttons["Menu"].tap()
    XCTAssertTrue(app.buttons["Server activity"].waitForExistence(timeout: 5))
    app.buttons["Server activity"].firstMatch.tap()
    XCTAssertTrue(app.staticTexts["Model calls"].waitForExistence(timeout: 6))
    shot("Server activity")
    app.buttons["Done"].firstMatch.tap()
    app.buttons["Home"].tap()
    app.buttons["Plans"].firstMatch.tap()
    XCTAssertTrue(app.buttons["Earlier plans"].waitForExistence(timeout: 5))
    app.buttons["Earlier plans"].tap()
    XCTAssertTrue(app.staticTexts["Printmaking"].firstMatch.waitForExistence(timeout: 5))
    shot("Plans")
    app.buttons["Done"].firstMatch.tap()
    app.buttons["Attach"].tap()
    let letter = app.staticTexts["Saturday printmaking"].firstMatch
    guard letter.waitForExistence(timeout: 5) else {
      return XCTFail("Cannot find the example attachment")
    }
    letter.tap()
    XCTAssertTrue(app.buttons["Inspect source"].waitForExistence(timeout: 5))
    XCTAssertTrue(app.buttons["Daily quote"].exists)
    shot("Attached")
    app.buttons["More suggestions"].tap()
    app.buttons["Suggestion tart"].tap()
    XCTAssertFalse(app.buttons["Inspect source"].exists)
    app.buttons["Discard suggestion"].tap()
    XCTAssertTrue(app.buttons["Inspect source"].waitForExistence(timeout: 4))
    app.buttons["Remove source"].tap()
    XCTAssertFalse(app.buttons["Inspect source"].exists)
    app.buttons["Collapse"].tap()
    let field = app.descendants(matching: .any)["Composer"].firstMatch
    field.tap()
    field.typeText("How long is this class?")
    app.buttons["Hide keyboard"].tap()
    app.buttons["Library"].tap()
    app.buttons["Mail"].tap()
    XCTAssertTrue(letter.waitForExistence(timeout: 4))
    letter.tap()
    app.buttons["Ask about this"].tap()
    XCTAssertTrue(app.buttons["Inspect source"].waitForExistence(timeout: 5))
    XCTAssertEqual(field.value as? String, "How long is this class?")
  }

  // This test stores a synthetic conversation. Run only against the example server.
  func testLeaveDuringReply() throws {
    let app = XCUIApplication()
    app.launch()
    guard app.buttons["1 to review"].waitForExistence(timeout: 8) else {
      return XCTFail("Pair the separate example before this test")
    }
    app.buttons["More suggestions"].tap()
    let title =
      "Chart a walk from the valley at 140 m to a ridge at 580 m, down to a pass at 410 m and up to the summit at 720 m."
    app.buttons["Suggestion ridge"].tap()
    app.buttons["Send"].tap()
    XCTAssertTrue(app.buttons["Stop"].waitForExistence(timeout: 4))
    app.buttons["New chat"].tap()
    XCTAssertTrue(app.buttons["More suggestions"].waitForExistence(timeout: 4))
    app.buttons["Menu"].tap()
    let recent = app.buttons[title].firstMatch
    guard recent.waitForExistence(timeout: 5) else { return XCTFail("Lost active conversation") }
    recent.tap()
    guard app.buttons["Toggle table"].waitForExistence(timeout: 110) else {
      return XCTFail("Lost the answer")
    }
    XCTAssertGreaterThan(app.buttons["Copy"].firstMatch.frame.minX, 4)
    let image = XCTAttachment(screenshot: app.screenshot())
    image.name = "Returned chart"
    image.lifetime = .keepAlways
    add(image)
    app.buttons["Toggle table"].tap()
    XCTAssertEqual(app.buttons["Toggle table"].value as? String, "Table")
    XCTAssertFalse(app.buttons["Jump to latest"].exists)
    let table = XCTAttachment(screenshot: app.screenshot())
    table.name = "Returned table"
    table.lifetime = .keepAlways
    add(table)
    app.buttons["Library"].tap()
    app.buttons["Home"].tap()
    XCTAssertTrue(app.buttons["Toggle table"].waitForExistence(timeout: 4))
    app.buttons["Copy"].firstMatch.tap()
    XCTAssertTrue(app.staticTexts["Copied"].waitForExistence(timeout: 2))
    app.buttons["New chat"].tap()
    let field = app.descendants(matching: .any)["Composer"].firstMatch
    field.tap()
    field.typeText("Original unsent draft")
    app.buttons["Hide keyboard"].tap()
    app.buttons["More suggestions"].tap()
    app.buttons["Suggestion tart"].tap()
    field.typeText(" Include mint.")
    app.buttons["Menu"].tap()
    recent.tap()
    XCTAssertTrue(app.buttons["Toggle table"].waitForExistence(timeout: 6))
    app.buttons["New chat"].tap()
    XCTAssertTrue(app.buttons["Discard suggestion"].waitForExistence(timeout: 4))
    XCTAssertTrue((field.value as? String)?.contains("Include mint") == true)
    app.buttons["Discard suggestion"].tap()
    XCTAssertEqual(field.value as? String, "Original unsent draft")
  }

  // Exercise real cancellation and a reply taller than the viewport.
  func testReadingAndStop() {
    let app = XCUIApplication()
    func shot(_ label: String) {
      let s = XCTAttachment(screenshot: app.screenshot())
      s.name = label
      s.lifetime = .keepAlways
      add(s)
    }
    app.launch()
    guard app.buttons["More suggestions"].waitForExistence(timeout: 9) else {
      return XCTFail("Home unavailable")
    }
    let editor = app.descendants(matching: .any)["Composer"].firstMatch
    editor.tap()
    let question =
      "Write a 16 shot silent film about a missing umbrella. Use numbered paragraphs and bold shot names. Give each shot one vivid sentence."
    editor.typeText(question)
    app.buttons["Temporary chat"].tap()
    app.buttons["Send"].tap()
    guard app.buttons["Stop"].waitForExistence(timeout: 6) else { return XCTFail("No Stop button") }
    app.buttons["Stop"].tap()
    guard app.buttons["Send"].waitForExistence(timeout: 4) else {
      shot("Stop issue")
      return XCTFail("Draft was lost")
    }
    XCTAssertEqual(editor.value as? String, question)
    shot("Stopped")
    app.buttons["Send"].tap()
    guard app.buttons["Jump to latest"].waitForExistence(timeout: 70) else {
      shot("No jump")
      return XCTFail("Long answer did not overflow")
    }
    shot("Midstream")
    guard app.buttons["Stop"].waitForNonExistence(timeout: 75) else {
      return XCTFail("Stream did not finish")
    }
    shot("Rest")
    XCTAssertEqual(
      app.staticTexts.matching(identifier: "Sent question").count, 1,
      "An empty cancelled turn was duplicated")
    XCTAssertTrue(app.buttons["Jump to latest"].isHittable)
    app.buttons["Jump to latest"].tap()
    XCTAssertTrue(app.buttons["Jump to latest"].waitForNonExistence(timeout: 4))
    shot("Bottom")
    app.swipeDown()
    XCTAssertTrue(app.buttons["Jump to latest"].waitForExistence(timeout: 3))
    editor.tap()
    guard app.buttons["Model"].waitForExistence(timeout: 4) else {
      return XCTFail("Keyboard controls missing")
    }
    shot("Reading")
    app.buttons["Hide keyboard"].tap()
    XCTAssertTrue(app.buttons["Jump to latest"].waitForExistence(timeout: 4))
    shot("Return")
  }

  // Real provider, fictional question. Run explicitly on a paired device.
  func testGroceryInteraction() {
    let app = XCUIApplication()
    func shot(_ label: String) {
      let s = XCTAttachment(screenshot: app.screenshot())
      s.name = label
      s.lifetime = .keepAlways
      add(s)
    }
    app.launch()
    guard app.buttons["More suggestions"].waitForExistence(timeout: 9) else {
      return XCTFail("Home unavailable")
    }
    app.buttons["More suggestions"].tap()
    app.buttons["Suggestion tart"].tap()
    app.buttons["Temporary chat"].tap()
    XCTAssertTrue(app.buttons["Hide keyboard"].waitForExistence(timeout: 4))
    shot("Composer")
    app.buttons["Send"].tap()
    shot("Waiting")
    let row = app.buttons["Item 1"]
    guard row.waitForExistence(timeout: 60) else {
      shot("Empty")
      return XCTFail("The response has no interactive list")
    }
    shot("First items")
    guard app.buttons["Stop"].waitForNonExistence(timeout: 65) else {
      return XCTFail("Stream never stopped")
    }
    let row2 = app.buttons["Item 2"]
    XCTAssertTrue(row2.exists)
    XCTAssertTrue(app.buttons["Item 4"].exists)
    XCTAssertFalse(app.activityIndicators.firstMatch.exists)
    let name = row.label
    let prose = app.descendants(matching: .any)["Answer prose"].firstMatch
    if prose.exists {
      let bullets = prose.staticTexts.matching(NSPredicate(format: "label CONTAINS[c] %@", name))
      XCTAssertEqual(bullets.count, 0, "The raw list appeared again above the interactive one.")
    }
    shot("Shopping")
    row.tap()
    row2.tap()
    XCTAssertTrue(row.isSelected && row2.isSelected)
    app.buttons["Reset"].tap()
    XCTAssertFalse(row.isSelected)
    app.buttons["Undo"].tap()
    XCTAssertTrue(row.isSelected && row2.isSelected)
    app.buttons["Library"].tap()
    app.buttons["Home"].tap()
    XCTAssertTrue(row.isSelected && row2.isSelected)
    shot("Checked")
    app.swipeUp()
    XCTAssertTrue(app.buttons["Copy"].firstMatch.waitForExistence(timeout: 4))
    shot("Scrolled")
    XCTAssertFalse(app.buttons["Jump to latest"].exists)
  }

  // Opt-in. Read-only, after testOrdinaryConversation has created the example.
  func testFindChat() {
    let app = XCUIApplication()
    app.launch()
    guard app.buttons["Menu"].waitForExistence(timeout: 7) else {
      return XCTFail("Home unavailable")
    }
    app.buttons["Menu"].tap()
    XCTAssertTrue(app.buttons["Search"].waitForExistence(timeout: 4))
    app.buttons["Search"].tap()
    let search = app.searchFields.firstMatch
    guard search.waitForExistence(timeout: 5) else { return XCTFail("Missing search") }
    search.tap()
    search.typeText("Test - Write four sentences about a lighthouse")
    let filter = app.buttons["Scope Chats"].firstMatch
    guard filter.waitForExistence(timeout: 5) else { return XCTFail("Missing scope") }
    filter.tap()
    XCTAssertTrue(filter.isSelected)
    let hit = app.buttons["Chat result"].firstMatch
    guard hit.waitForExistence(timeout: 5) else { return XCTFail("No chat result") }
    hit.tap()
    XCTAssertTrue(app.buttons["Copy"].firstMatch.waitForExistence(timeout: 8))
    XCTAssertTrue(app.descendants(matching: .any)["Sent question"].firstMatch.exists)
    app.buttons["New chat"].tap()
    app.buttons["More suggestions"].tap()
    app.buttons["Suggestion sound"].tap()
    let s = XCTAttachment(screenshot: app.screenshot())
    s.name = "Staged"
    s.lifetime = .keepAlways
    add(s)
    app.buttons["Discard suggestion"].tap()
    XCTAssertTrue(app.buttons["Suggestion ridge"].waitForExistence(timeout: 4))
  }

  // Opt-in. Creates one persistent fictional conversation on the paired server.
  func testOrdinaryConversation() {
    let app = XCUIApplication()
    func shot(_ name: String) {
      let photo = XCTAttachment(screenshot: app.screenshot())
      photo.name = name
      photo.lifetime = .keepAlways
      add(photo)
    }
    app.launch()
    let field = app.descendants(matching: .any)["Composer"].firstMatch
    guard field.waitForExistence(timeout: 9) else { return XCTFail("No composer") }
    XCTAssertFalse(app.buttons["Temporary chat"].exists)
    shot("Resting")
    field.tap()
    XCTAssertTrue(app.buttons["Temporary chat"].waitForExistence(timeout: 3))
    XCTAssertTrue(app.buttons["Daily quote"].exists)
    shot("Focus")
    app.buttons["More suggestions"].tap()
    XCTAssertTrue(app.buttons["Suggestion sound"].waitForExistence(timeout: 3))
    shot("Choices")
    app.buttons["Suggestion sound"].tap()
    XCTAssertTrue(app.buttons["Discard suggestion"].waitForExistence(timeout: 3))
    shot("Try")
    app.buttons["Discard suggestion"].tap()
    app.buttons["Collapse"].tap()
    field.tap()
    let title =
      "Test - Write four sentences about a lighthouse at dawn. Give the scene a title and let the last sound surprise me."
    field.typeText(title)
    XCTAssertFalse(app.buttons["Daily quote"].exists)
    XCTAssertEqual(app.buttons["Temporary chat"].value as? String, "Off")
    shot("Draft")
    app.buttons["Send"].tap()
    guard app.buttons["Stop"].waitForExistence(timeout: 6) else { return XCTFail("No active turn") }
    shot("Opening")
    let began = Date()
    for name in ["First", "Second", "Third", "Fourth", "Fifth", "Sixth", "Seventh", "Eighth"] {
      if Date().timeIntervalSince(began) > 4 { break }
      shot(name)
      Thread.sleep(forTimeInterval: 0.14)
    }
    guard app.buttons["Copy"].firstMatch.waitForExistence(timeout: 95) else {
      shot("Issue")
      return XCTFail("Missing reply")
    }
    shot("Answer")
    app.buttons["New chat"].tap()
    XCTAssertTrue(app.buttons["Daily quote"].waitForExistence(timeout: 4))
    app.buttons["Menu"].tap()
    let chat = app.buttons.matching(
      NSPredicate(format: "label BEGINSWITH %@", "Test - Write four sentences")
    ).firstMatch
    guard chat.waitForExistence(timeout: 6) else { return XCTFail("Missing conversation") }
    chat.tap()
    XCTAssertTrue(app.buttons["Copy"].firstMatch.waitForExistence(timeout: 8))
    XCTAssertEqual(app.descendants(matching: .any).matching(identifier: "Sent question").count, 1)
    shot("Reopened")
  }

  // Run explicitly on a paired, private test simulator.
  func testLiveReply() throws {
    let app = XCUIApplication()
    app.launch()
    XCTAssertTrue(app.buttons["More suggestions"].waitForExistence(timeout: 8))
    app.buttons["More suggestions"].tap()
    let prompt = app.buttons["Suggestion ridge"]
    XCTAssertTrue(prompt.waitForExistence(timeout: 3))
    prompt.tap()
    app.buttons["Temporary chat"].tap()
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
