import XCTest

/// Fork (remote voice): the voice screen against the in-memory `FakeMac`, with
/// a fake microphone that hears `-supacode-uitest-speech64`.
@MainActor
final class VoiceSessionUITests: XCTestCase {
  private var app: XCUIApplication!

  private func launch(hearing words: String, _ extra: [String] = []) {
    continueAfterFailure = false
    app = XCUIApplication()
    app.launchArguments =
      ["-supacode-uitest-fake", "-supacode-uitest-speech64", Data(words.utf8).base64EncodedString()] + extra
    app.launch()
    XCTAssertTrue(app.staticTexts["main"].waitForExistence(timeout: 10), "snapshot never loaded")
    app.buttons["voice-session"].tap()
    let transcript = app.staticTexts["voice-transcript"]
    XCTAssertTrue(transcript.waitForExistence(timeout: 5), "the voice screen never listened")
    XCTAssertEqual(transcript.label, words)
  }

  private func label(containing text: String) -> XCUIElement {
    app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", text)).firstMatch
  }

  func testANamedProjectSendsAndOpensTheSession() {
    launch(hearing: "In demo repo, fix the retry")
    let send = app.buttons["voice-send"]
    XCTAssertTrue(send.isEnabled, "a named project should be enough to send")
    send.tap()
    XCTAssertTrue(app.buttons["voice-microphone"].waitForNonExistence(timeout: 10), "the voice screen stayed open")
    // Only the prompt's path is typed.
    XCTAssertTrue(
      label(containing: "sent: claude --permission-mode plan -- \"$(cat '/fake/inbox/prompt.txt')\"")
        .waitForExistence(timeout: 10), "the new session never opened")
  }

  func testAnUnclearProjectWaitsForATap() {
    launch(hearing: "Fix the retry")
    let send = app.buttons["voice-send"]
    XCTAssertFalse(send.isEnabled, "no project was named")
    app.buttons["voice-project"].tap()
    app.buttons["demo-repo"].firstMatch.tap()
    XCTAssertTrue(send.wait(for: \.isEnabled, toEqual: true, timeout: 5))
  }

  func testAFailedSendKeepsTheWords() {
    launch(hearing: "In demo repo, fix the retry", ["-supacode-uitest-upload-fails"])
    app.buttons["voice-send"].tap()
    XCTAssertTrue(app.descendants(matching: .any)["voice-problem"].firstMatch.waitForExistence(timeout: 10))
    let editor = app.descendants(matching: .any)["voice-editor"].firstMatch
    XCTAssertEqual(editor.value as? String, "In demo repo, fix the retry")
    // Closed and opened again, they are still there.
    app.buttons["voice-close"].tap()
    app.buttons["voice-session"].tap()
    XCTAssertTrue(editor.waitForExistence(timeout: 5))
    XCTAssertEqual(editor.value as? String, "In demo repo, fix the retry")
  }
}
