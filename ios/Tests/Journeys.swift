import XCTest

@MainActor final class Journeys: XCTestCase {
  func testFeedbackLab() {
    let app = XCUIApplication()
    app.launch()
    XCTAssertTrue(app.buttons["Library"].waitForExistence(timeout: 8))
    app.buttons["Library"].tap()
    app.buttons["Utilities"].tap()
    app.swipeUp()
    let lab = app.buttons["Design Lab"]
    XCTAssertTrue(lab.waitForExistence(timeout: 4))
    lab.tap()
    let answers = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Interactive answers")).firstMatch
    XCTAssertTrue(answers.waitForExistence(timeout: 4))
    answers.tap()
    let bag = app.buttons["Camera bag"]
    XCTAssertTrue(bag.waitForExistence(timeout: 5))
    bag.tap()
    let row = app.buttons["Battery · 60 g"]
    XCTAssertTrue(row.waitForExistence(timeout: 5))
    if !row.isHittable { app.swipeUp() }
    row.tap()
    XCTAssertTrue(app.staticTexts["940 g"].waitForExistence(timeout: 4))
    XCTAssertEqual(row.value as? String, "Checked")
    row.tap()
    let cleared = NSPredicate(format: "value == %@", "Unchecked")
    expectation(for: cleared, evaluatedWith: row)
    waitForExpectations(timeout: 4)
    app.buttons["Done"].tap()
    for _ in 0..<5 where !app.buttons["Scope Saved"].isHittable { app.swipeUp() }
    app.buttons["Scope Saved"].tap()
    XCTAssertTrue(app.buttons["Scope Saved"].isSelected)
    app.buttons["Motion"].tap()
    let effort = app.descendants(matching: .any)["Response effort preview"].firstMatch
    XCTAssertTrue(effort.waitForExistence(timeout: 4))
    let start = effort.coordinate(withNormalizedOffset: CGVector(dx: 0.32, dy: 0.52))
    let end = effort.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.52))
    start.press(forDuration: 0.15, thenDragTo: end)
    XCTAssertEqual(effort.value as? String, "Ultra")
    let view = XCTAttachment(screenshot: app.screenshot())
    view.name = "Feedback"
    view.lifetime = .keepAlways
    add(view)
    app.swipeUp()
    for example in ["Check", "Uncheck", "Selection", "Send", "Log set", "Success"] {
      let button = app.buttons[example]
      for _ in 0..<2 where !button.isHittable { app.swipeUp() }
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
    app.buttons["Finish model choice"].tap()
    XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 3))
    XCTAssertEqual(composer.value as? String, "Keep this question")
    XCTAssertTrue(app.keyboards.firstMatch.exists)
  }

  func testChatUploadLimits() {
    let app = XCUIApplication()
    app.launch()
    let attach = app.buttons["Attach"].firstMatch
    XCTAssertTrue(attach.waitForExistence(timeout: 8))
    attach.tap()
    XCTAssertTrue(app.staticTexts["Up to 24 files · 100 MiB total"].waitForExistence(timeout: 5))
    XCTAssertTrue(app.buttons["Files"].firstMatch.exists)
  }

  func testQuietHome() {
    let app = XCUIApplication()
    app.launch()
    let quote = app.buttons["Daily quote"]
    XCTAssertTrue(quote.waitForExistence(timeout: 8))
    XCTAssertFalse(app.buttons["More suggestions"].exists)
    XCTAssertFalse(app.buttons["Featured discovery"].exists)
    quote.tap()
    XCTAssertTrue(quote.exists)
    let field = app.descendants(matching: .any)["Composer"].firstMatch
    field.tap()
    field.typeText("Keep this draft")
    app.buttons["Hide keyboard"].tap()
    XCTAssertFalse(app.buttons["More suggestions"].exists)
    XCTAssertEqual(field.value as? String, "Keep this draft")
  }

  private func compose(_ text: String, in app: XCUIApplication) {
    let field = app.descendants(matching: .any)["Composer"].firstMatch
    field.tap()
    field.typeText(text)
  }

  func testComposeAndRestore() {
    let app = XCUIApplication()
    app.launch()
    let field = app.descendants(matching: .any)["Composer"].firstMatch
    guard field.waitForExistence(timeout: 6) else { return XCTFail("Composer unavailable") }
    XCTAssertFalse(app.buttons["Temporary chat"].exists)
    field.tap()
    XCTAssertTrue(app.buttons["Daily quote"].waitForExistence(timeout: 3))
    XCTAssertFalse(app.buttons["More suggestions"].exists)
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
    XCTAssertTrue(app.buttons["Month"].waitForExistence(timeout: 4))
    XCTAssertTrue(app.buttons["Week"].firstMatch.isSelected)
    app.buttons["Month"].firstMatch.tap()
    XCTAssertTrue(app.buttons["Month"].firstMatch.isSelected)
    app.buttons["Menu"].tap()
    XCTAssertTrue(app.buttons["Search"].waitForExistence(timeout: 3))
  }

  func testHealthSettings() {
    let app = XCUIApplication()
    app.launch()
    XCTAssertTrue(app.buttons["Health"].waitForExistence(timeout: 8))
    app.buttons["Health"].firstMatch.tap()
    XCTAssertTrue(app.buttons["Month"].waitForExistence(timeout: 4))
    XCTAssertFalse(app.switches["Show steps on chart"].exists)
    XCTAssertFalse(app.buttons["Use Apple Health"].exists)
    app.buttons["Menu"].tap()
    let settings = app.buttons["Settings"].firstMatch
    XCTAssertTrue(settings.waitForExistence(timeout: 4))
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
    XCTAssertFalse(app.buttons["Saved"].isSelected)
    XCTAssertTrue(app.buttons["Discoveries"].exists)
    XCTAssertLessThan(app.buttons["Discoveries"].frame.minY, app.buttons["Saved"].frame.minY)
    XCTAssertTrue(app.buttons["Mail"].exists)
    XCTAssertTrue(app.buttons["Messages"].exists)
    XCTAssertFalse(app.buttons["Word practice"].exists)
    app.buttons["Messages"].firstMatch.tap()
    XCTAssertTrue(app.navigationBars["Messages"].waitForExistence(timeout: 4))
    app.navigationBars.buttons.element(boundBy: 0).tap()
    XCTAssertTrue(app.buttons["Discoveries"].waitForExistence(timeout: 4))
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
    XCTAssertTrue(app.navigationBars["Discoveries"].waitForExistence(timeout: 4))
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

  // Paired example server with two multi-component replies.
  // Opt in with an isolated server that interrupts the stream after the first delta.
  private func submitSample(_ title: String) -> XCUIApplication {
    let app = XCUIApplication()
    app.launch()
    let input = app.descendants(matching: .any)["Composer"].firstMatch
    XCTAssertTrue(input.waitForExistence(timeout: 7))
    input.tap()
    input.typeText(title)
    app.buttons["Send"].tap()
    return app
  }

  func testStopSavedReply() {
    let app = submitSample("Check Stop")
    let stop = app.buttons["Stop"]
    XCTAssertTrue(stop.waitForExistence(timeout: 5))
    stop.tap()
    XCTAssertTrue(app.staticTexts["Stopped"].waitForExistence(timeout: 5))
    XCTAssertTrue(app.buttons["Send"].waitForExistence(timeout: 4))
  }

  // Run in two stages, uninstalling the isolated app while the fixture is paused.
  func testStartIndependentReply() {
    let app = submitSample("Independent reply")
    XCTAssertTrue(app.staticTexts["Started on device."].waitForExistence(timeout: 10))
    XCTAssertTrue(app.buttons["Stop"].exists)
  }

  func testRecoverIndependentReply() {
    let app = XCUIApplication()
    app.launch()
    XCTAssertTrue(app.buttons["Menu"].waitForExistence(timeout: 8))
    app.buttons["Menu"].tap()
    let item = app.buttons["Independent reply"].firstMatch
    XCTAssertTrue(item.waitForExistence(timeout: 8))
    item.tap()
    XCTAssertTrue(
      app.staticTexts["Started on device. Finished without device."].waitForExistence(timeout: 8))
    XCTAssertEqual(app.descendants(matching: .any).matching(identifier: "Sent question").count, 1)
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
    let scale = app.descendants(matching: .any)["Reasoning level"].firstMatch
    func chooseMax() {
      XCTAssertTrue(scale.waitForExistence(timeout: 5))
      XCTAssertEqual(scale.elementType, .slider)
      let drag = scale.coordinate(withNormalizedOffset: CGVector(dx: 0.32, dy: 0.5))
      drag.press(
        forDuration: 0.1,
        thenDragTo: scale.coordinate(withNormalizedOffset: CGVector(dx: 0.97, dy: 0.5)))
    }
    XCTAssertTrue(modes.waitForExistence(timeout: 3))
    modes.tap()
    chooseMax()
    XCTAssertEqual(scale.value as? String, "Ultra")
    func capture(_ name: String) {
      let shot = XCTAttachment(screenshot: app.screenshot())
      shot.name = name
      shot.lifetime = .keepAlways
      add(shot)
    }
    capture("Codex")
    scale.coordinate(withNormalizedOffset: CGVector(dx: 0.23, dy: 0.5)).tap()
    XCTAssertEqual(scale.value as? String, "Medium")
    capture("Medium")
    app.buttons["Choose model"].tap()
    let luna = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'GPT-6 Luna'")).firstMatch
    XCTAssertTrue(luna.waitForExistence(timeout: 5))
    luna.tap()
    chooseMax()
    XCTAssertNotEqual(scale.value as? String, "Ultra")
    capture("Luna")
    if app.buttons["Mac Studio"].exists {
      app.buttons["Mac Studio"].tap()
      chooseMax()
      XCTAssertEqual(scale.value as? String, "Extra high")
      capture("Studio")
      app.buttons["Codex"].tap()
    }
    app.buttons["Finish model choice"].tap()
    XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 4))
    XCTAssertEqual(composer.value as? String, "A question to keep")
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
    app.swipeUp()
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
    app.buttons["Remove source"].tap()
    XCTAssertFalse(app.buttons["Inspect source"].exists)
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
    compose("Chart a walk from valley to summit from 140 to 740 metres.", in: app)
    app.buttons["Send"].tap()
    XCTAssertTrue(app.buttons["Stop"].waitForExistence(timeout: 4))
    app.buttons["New chat"].tap()
    XCTAssertTrue(app.buttons["Daily quote"].waitForExistence(timeout: 4))
    app.buttons["Menu"].tap()
    let recent = app.buttons.matching(identifier: "Recent chat").firstMatch
    guard recent.waitForExistence(timeout: 5) else { return XCTFail("Lost active conversation") }
    recent.tap()
    XCTAssertTrue(app.buttons["Copy"].firstMatch.waitForExistence(timeout: 110))
    app.buttons["Library"].tap()
    app.buttons["Home"].tap()
    app.buttons["Copy"].firstMatch.tap()
    XCTAssertTrue(app.staticTexts["Copied"].waitForExistence(timeout: 2))
    app.buttons["New chat"].tap()
    let field = app.descendants(matching: .any)["Composer"].firstMatch
    field.tap()
    field.typeText("Original unsent draft")
    app.buttons["Hide keyboard"].tap()
    app.buttons["Menu"].tap()
    recent.tap()
    XCTAssertTrue(app.buttons["Copy"].firstMatch.waitForExistence(timeout: 6))
    app.buttons["New chat"].tap()
    XCTAssertTrue(field.waitForExistence(timeout: 4))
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
    guard app.buttons["Daily quote"].waitForExistence(timeout: 9) else {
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
      app.descendants(matching: .any).matching(identifier: "Sent question").count, 1,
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
    let filter = app.buttons["Scope Bok chats"].firstMatch
    guard filter.waitForExistence(timeout: 5) else { return XCTFail("Missing scope") }
    filter.tap()
    XCTAssertTrue(filter.isSelected)
    let hit = app.buttons["Chat result"].firstMatch
    guard hit.waitForExistence(timeout: 5) else { return XCTFail("No chat result") }
    hit.tap()
    XCTAssertTrue(app.buttons["Copy"].firstMatch.waitForExistence(timeout: 8))
    XCTAssertTrue(app.descendants(matching: .any)["Sent question"].firstMatch.exists)
    app.buttons["New chat"].tap()
    XCTAssertTrue(app.buttons["Daily quote"].waitForExistence(timeout: 4))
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
    let chat = app.buttons.matching(identifier: "Recent chat").firstMatch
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
    XCTAssertTrue(app.buttons["Daily quote"].waitForExistence(timeout: 8))
    compose("Chart a walk from valley to summit from 140 to 740 metres.", in: app)
    app.buttons["Temporary chat"].tap()
    XCTAssertTrue(app.buttons["Send"].waitForExistence(timeout: 4))
    app.buttons["Send"].tap()
    XCTAssertTrue(app.buttons["Copy"].firstMatch.waitForExistence(timeout: 120))
    let image = XCTAttachment(screenshot: app.screenshot())
    image.name = "Live chart"
    image.lifetime = .keepAlways
    add(image)
    app.buttons["Copy"].firstMatch.tap()
    XCTAssertTrue(app.staticTexts["Copied"].waitForExistence(timeout: 4))
  }
}
