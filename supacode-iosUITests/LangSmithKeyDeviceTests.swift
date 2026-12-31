import XCTest

/// Fork (LangGraph runs): puts a LangSmith key into Supacode Remote on a real
/// device through the app's own key form, so the app stores it in its own
/// Keychain. Skipped unless LANGSMITH_API_KEY is set (pass it to xcodebuild as
/// TEST_RUNNER_LANGSMITH_API_KEY). Runs the real app: no fakes.
@MainActor
final class LangSmithKeyDeviceTests: XCTestCase {
  func testStoresTheKeyAndListsRuns() throws {
    let key = ProcessInfo.processInfo.environment["LANGSMITH_API_KEY"] ?? ""
    try XCTSkipIf(key.isEmpty, "Set TEST_RUNNER_LANGSMITH_API_KEY to store a key on this device")
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launch()

    let runs = app.buttons["langgraph-runs"]
    XCTAssertTrue(runs.waitForExistence(timeout: 20), "no LangGraph Runs button")
    runs.tap()

    // With a key already stored, open the form from the toolbar to replace it.
    let field = app.secureTextFields.firstMatch
    if !field.waitForExistence(timeout: 5) {
      let keyButton = app.buttons["LangSmith Key"]
      XCTAssertTrue(keyButton.waitForExistence(timeout: 5), "no key form or key button")
      keyButton.tap()
    }
    XCTAssertTrue(field.waitForExistence(timeout: 5), "no key field")
    field.tap()
    field.typeText(key)

    let save = app.buttons["Save Key"].exists ? app.buttons["Save Key"] : app.buttons["Replace Key"]
    XCTAssertTrue(save.waitForExistence(timeout: 5))
    save.tap()

    // iOS may offer to save the "password"; decline.
    let notNow = app.buttons["Not Now"]
    if notNow.waitForExistence(timeout: 3) { notNow.tap() }

    // The form closes once LangSmith accepts the key; the toolbar then offers to replace it.
    XCTAssertTrue(app.buttons["LangSmith Key"].waitForExistence(timeout: 30), "LangSmith didn't accept the key")
    XCTAssertFalse(app.staticTexts["LangSmith rejected the API key. Check it in settings."].exists)
    let shot = XCTAttachment(screenshot: app.screenshot())
    shot.lifetime = .keepAlways
    shot.name = "runs-after-key"
    add(shot)
  }
}
