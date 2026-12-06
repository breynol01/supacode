import XCTest

/// Drives Supacode Remote against the in-memory `FakeMac` (see
/// `supacode-ios/App/UITestSupport.swift`). Deterministic: no SSH, no Mac.
///
/// Fake fixture: repository `demo-repo` with worktrees `main` (tab `zsh`),
/// `working-y` (tabs `shell`, then `Busy Agent` with a working agent),
/// `feature-x` (tab `Claude Code`, agent waiting for input) and the pinned,
/// idle `pinned-z` (tab `notes`).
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

  /// Agent state is the Mac's indicators (agent mark, attention dot), not a
  /// text line; VoiceOver still hears it from the indicators' label.
  func testListShowsAgentIndicatorsInsteadOfStatusText() {
    XCTAssertTrue(app.staticTexts["feature-x"].exists)
    XCTAssertTrue(app.staticTexts["demo-repo · 2 tabs"].exists, "working-y's caption should be repo and tabs")
    let statusText = NSPredicate(
      format: "label CONTAINS 'is waiting for you' OR label CONTAINS 'is working' OR label CONTAINS 'hit an error'")
    XCTAssertEqual(app.staticTexts.matching(statusText).count, 0, "the status text line should be gone")

    let waiting = app.descendants(matching: .any)["agent-status-feature-x"]
    XCTAssertTrue(waiting.exists, "no agent indicators on feature-x")
    XCTAssertEqual(waiting.label, "Claude Code, needs your attention")
    let working = app.descendants(matching: .any)["agent-status-working-y"]
    XCTAssertTrue(working.exists, "no agent indicators on working-y")
    XCTAssertEqual(working.label, "Claude Code, working")
    // The busy title shimmers but is still one readable label.
    XCTAssertEqual(app.staticTexts.matching(identifier: "working-y").count, 1)
    XCTAssertFalse(app.descendants(matching: .any)["agent-status-main"].exists)
    XCTAssertFalse(app.descendants(matching: .any)["agent-status-pinned-z"].exists)
  }

  /// Pinned sits above Active, as on the Mac, even when the pinned worktree is idle.
  func testPinnedSectionIsAboveActive() {
    let pinnedHeader = app.staticTexts["pinned-section"]
    XCTAssertTrue(pinnedHeader.exists, "no Pinned section")
    let pinned = app.staticTexts["pinned-z"]
    let active = app.staticTexts["active-section"]
    XCTAssertTrue(pinned.exists)
    XCTAssertLessThan(pinnedHeader.frame.minY, pinned.frame.minY)
    XCTAssertLessThan(pinned.frame.minY, active.frame.minY, "pinned rows should sit above the Active section")
  }

  /// Active worktrees float into a top section, most urgent first; idle ones
  /// stay under their repository.
  func testActiveWorktreesAreOnTopByUrgency() {
    let active = app.staticTexts["active-section"]
    XCTAssertTrue(active.exists, "no Active section")
    let waiting = app.staticTexts["feature-x"]
    let working = app.staticTexts["working-y"]
    let main = app.staticTexts["main"]
    let repoHeader = app.staticTexts["demo-repo"]
    XCTAssertTrue(working.exists)
    XCTAssertLessThan(active.frame.minY, waiting.frame.minY)
    XCTAssertLessThan(waiting.frame.minY, working.frame.minY, "needs-you should sort above working")
    XCTAssertLessThan(working.frame.minY, repoHeader.frame.minY, "active rows should sit above the repo section")
    XCTAssertLessThan(repoHeader.frame.minY, main.frame.minY, "main should stay under its repo")
  }

  func testAgentTabIsListedFirst() {
    openWorktree("working-y")
    // Prefix match: an agent tab's label also carries its "Claude Code · Working" line.
    let agentTab = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Busy Agent")).firstMatch
    let shell = app.buttons["shell"]
    XCTAssertTrue(agentTab.waitForExistence(timeout: 5))
    XCTAssertLessThan(agentTab.frame.minY, shell.frame.minY, "the agent tab should come first")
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

  func testUnarchiveWorktree() {
    openWorktree("feature-x")
    app.buttons["Archive Worktree"].tap()
    app.alerts.buttons["Archive"].tap()
    XCTAssertTrue(waitForNonExistence(app.staticTexts["feature-x"], timeout: 5))
    app.buttons["Show Archived"].tap()
    let row = app.staticTexts["feature-x"]
    XCTAssertTrue(row.waitForExistence(timeout: 5), "archived row not shown")
    row.swipeLeft()
    app.buttons["Unarchive"].tap()
    // Back among live worktrees: still listed once "Show Archived" is off again.
    app.buttons["Show Archived"].tap()
    XCTAssertTrue(app.staticTexts["feature-x"].waitForExistence(timeout: 5), "unarchive didn't stick")
  }

  // MARK: Claude chat.

  /// A tab running Claude opens as chat; a question on its screen becomes buttons.
  func testClaudeTabOpensAsChatAndAnswersAQuestion() {
    openWorktree("feature-x")
    tab("Claude Code").tap()
    XCTAssertTrue(app.staticTexts["Pick a color for the theme"].waitForExistence(timeout: 10), "chat never loaded")
    let blue = app.buttons["choice-2"]
    XCTAssertTrue(blue.waitForExistence(timeout: 5), "question card missing")
    // Pills would type into the open question, so they wait until it's answered.
    XCTAssertFalse(app.buttons["pill-model"].isEnabled)
    XCTAssertFalse(app.buttons["pill-compact"].isEnabled)
    // Option descriptions come from the transcript, collapsed until asked for.
    XCTAssertFalse(app.staticTexts["choice-detail-2"].exists)
    app.buttons["choice-detail-toggle-2"].tap()
    XCTAssertTrue(app.staticTexts["choice-detail-2"].waitForExistence(timeout: 5), "description never expanded")
    blue.tap()
    XCTAssertTrue(app.staticTexts["You picked Blue"].waitForExistence(timeout: 10))
    XCTAssertFalse(app.buttons["choice-2"].exists)
    XCTAssertTrue(app.buttons["pill-model"].isEnabled)
  }

  func testSendStopAndSwitchModeFromChat() {
    openWorktree("working-y")
    tab("Busy Agent").tap()
    let stop = app.buttons["pill-stop"]
    XCTAssertTrue(stop.waitForExistence(timeout: 10), "no Stop while busy")
    stop.tap()
    XCTAssertTrue(waitForNonExistence(stop, timeout: 10), "Stop didn't interrupt")

    let composer = app.textFields["claude-composer"]
    XCTAssertTrue(composer.waitForExistence(timeout: 5))
    composer.tap()
    composer.typeText("hello there")
    app.buttons["claude-send"].tap()
    XCTAssertTrue(app.staticTexts["Echo: hello there"].waitForExistence(timeout: 10))

    let mode = app.buttons["pill-mode"]
    XCTAssertTrue(mode.label.contains("Accept edits"), "mode was \(mode.label)")
    mode.tap()
    app.buttons["Plan"].tap()
    let plan = NSPredicate(format: "label CONTAINS 'Plan'")
    XCTAssertEqual(
      XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: plan, object: mode)], timeout: 15), .completed)
  }

  private func tab(_ title: String) -> XCUIElement {
    let element = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", title)).firstMatch
    XCTAssertTrue(element.waitForExistence(timeout: 5), "tab \(title) missing")
    return element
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
