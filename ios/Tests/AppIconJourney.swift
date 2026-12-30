import XCTest

@MainActor final class AppIconJourney: XCTestCase {
  // This flow changes the Home Screen icon and belongs on a dedicated simulator only.
  #if targetEnvironment(simulator)
    func testSwitchAndRestore() throws {
      let app = XCUIApplication()
      let home = XCUIApplication(bundleIdentifier: "com.apple.springboard")
      let names = ["Listening", "Resting", "Reflecting"]

      func capture(_ name: String) {
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
      }

      func openPicker() throws {
        app.launch()
        for name in ["Menu", "Settings", "App Icon"] {
          let button = app.buttons[name].firstMatch
          guard button.waitForExistence(timeout: 6) else {
            capture("Missing " + name)
            XCTFail("Could not open " + name)
            throw CocoaError(.coderValueNotFound)
          }
          button.tap()
        }
        XCTAssertTrue(app.buttons["Listening"].waitForExistence(timeout: 4))
      }

      func verify(_ name: String) {
        let selected = app.buttons[name]
        XCTAssertTrue(selected.wait(for: \.isSelected, toEqual: true, timeout: 6))
        XCTAssertEqual(names.filter { app.buttons[$0].isSelected }, [name])
        capture(name + " picker")
      }

      try openPicker()
      verify("Listening")
      app.buttons["Listening"].tap()
      XCTAssertFalse(home.alerts.firstMatch.exists)
      for name in ["Resting", "Reflecting", "Listening"] {
        app.buttons[name].tap()
        if home.alerts.buttons["OK"].firstMatch.waitForExistence(timeout: 2) {
          home.alerts.buttons["OK"].firstMatch.tap()
        } else if app.alerts.buttons["OK"].firstMatch.exists {
          app.alerts.buttons["OK"].firstMatch.tap()
        }
        verify(name)
        XCUIDevice.shared.press(.home)
        XCTAssertTrue(home.icons["Bok"].firstMatch.waitForExistence(timeout: 5))
        capture(name + " Home Screen")
        app.terminate()
        try openPicker()
        verify(name)
      }
    }
  #endif
}
