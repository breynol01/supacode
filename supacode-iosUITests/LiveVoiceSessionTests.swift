import XCTest

/// Fork (remote voice): starts a real session on this Mac over SSH from
/// scripted words (`make test-ios-live-voice LIVE_SPEECH="…"`). It leaves a
/// randomly named worktree with Claude running: check the first message in
/// Claude's transcript, then delete the worktree.
@MainActor
final class LiveVoiceSessionTests: XCTestCase {
  func testSpokenWordsStartASession() throws {
    let environment = ProcessInfo.processInfo.environment
    guard environment["SUPACODE_LIVE"] == "1", let words = environment["SUPACODE_LIVE_SPEECH64"], !words.isEmpty
    else {
      throw XCTSkip("Run make test-ios-live-voice")
    }
    continueAfterFailure = false
    let app = XCUIApplication()
    // Base64 all the way: xcodebuild and XCUITest escape quotes and shell characters.
    app.launchArguments = ["-supacode-uitest", "-supacode-uitest-speech64", words]
    app.launch()
    XCTAssertTrue(app.staticTexts["active-section"].waitForExistence(timeout: 30), "never connected to the Mac")
    app.buttons["voice-session"].tap()
    let send = app.buttons["voice-send"]
    XCTAssertTrue(send.waitForExistence(timeout: 5))
    XCTAssertTrue(send.wait(for: \.isEnabled, toEqual: true, timeout: 5), "the words must name a project")
    send.tap()
    // Send turns into a spinner at once; the microphone goes with the screen.
    let closed = app.buttons["voice-microphone"].waitForNonExistence(timeout: 90)
    let problem = app.descendants(matching: .any)["voice-problem"].firstMatch
    XCTAssertTrue(closed, problem.exists ? problem.label : "the session never started")
  }
}
