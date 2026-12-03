import XCTest

/// Drives Supacode Remote against the in-memory `FakeMac` (see
/// `supacode-ios/App/UITestSupport.swift`). Deterministic: no SSH, no Mac.
///
/// Fake fixture: repository `demo-repo` with worktrees `main` (tab `zsh`) and
/// `feature-x` (tab `Claude Code`, agent waiting for input).
@MainActor
final class FakeMacUITests: XCTestCase {
  private var app: XCUIApplication!

  override func setUp() async throws {
    continueAfterFailure = false
    app = XCUIApplication()
    app.launchArguments = ["-supacode-uitest-fake"]
    app.launch()
    XCTAssertTrue(app.staticTexts["main"].waitForExistence(timeout: 10), "snapshot never loaded")
  }

  func testListShowsWorktreesAndAgentStatus() {
    XCTAssertTrue(app.staticTexts["feature-x"].exists)
    XCTAssertTrue(app.staticTexts["Claude Code is waiting for you"].exists)
  }

  func testCreateWorktreeOpensIt() {
    app.buttons["New Worktree"].firstMatch.tap()
    let branch = app.textFields["Branch name (blank for a random name)"]
    XCTAssertTrue(branch.waitForExistence(timeout: 5))
    branch.tap()
    branch.typeText("ui-branch")
    app.buttons["Create"].tap()
    // Creating selects the new worktree, which pushes its detail on iPhone.
    XCTAssertTrue(app.navigationBars["ui-branch"].waitForExistence(timeout: 5))
    XCTAssertTrue(app.buttons["ui-branch 1"].exists)
  }

  /// Regression: the alert's dismissal cleared the target tab before the Send
  /// action read it, so nothing was sent.
  func testSendALineReachesTheTab() {
    openWorktree("main")
    app.buttons["zsh"].press(forDuration: 1.0)
    app.buttons["Send a Line…"].tap()
    let field = app.alerts.textFields.firstMatch
    XCTAssertTrue(field.waitForExistence(timeout: 5))
    field.typeText("echo hi")
    app.alerts.buttons["Send"].tap()
    XCTAssertTrue(app.buttons["sent: echo hi"].waitForExistence(timeout: 5))
  }

  func testNewTabOpensTerminalAndDoneDetaches() {
    openWorktree("main")
    app.buttons["New Tab"].tap()
    let field = app.alerts.textFields.firstMatch
    XCTAssertTrue(field.waitForExistence(timeout: 5))
    field.typeText("htop")
    app.alerts.buttons["Open"].tap()
    let done = app.buttons["Done"]
    XCTAssertTrue(done.waitForExistence(timeout: 5), "terminal never opened")
    done.tap()
    XCTAssertTrue(app.buttons["New Tab"].waitForExistence(timeout: 5), "Done didn't dismiss the terminal")
    XCTAssertTrue(app.buttons["htop"].exists)
  }

  func testArchiveWorktree() {
    openWorktree("feature-x")
    app.buttons["Archive Worktree"].tap()
    app.alerts.buttons["Archive"].tap()
    // Archived worktrees are hidden unless "Show Archived" is on.
    XCTAssertTrue(app.staticTexts["main"].waitForExistence(timeout: 5))
    XCTAssertTrue(waitForNonExistence(app.staticTexts["feature-x"], timeout: 5))
  }

  private func openWorktree(_ name: String) {
    app.staticTexts[name].tap()
    XCTAssertTrue(app.navigationBars[name].waitForExistence(timeout: 5))
  }

  private func waitForNonExistence(_ element: XCUIElement, timeout: TimeInterval) -> Bool {
    let expectation = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: element)
    return XCTWaiter.wait(for: [expectation], timeout: timeout) == .completed
  }
}
