import UIKit
import XCTest

/// Drives Supacode Remote against the in-memory `FakeMac` (see
/// `supacode-ios/App/UITestSupport.swift`). Deterministic: no SSH, no Mac.
///
/// Fake fixture: repository `demo-repo` with worktrees `main` (tab `zsh`),
/// `pinned-p` (pinned, PR #42, context 72%, 2 unread), `working-y` (tabs `shell`, then `Busy Agent` with a working agent),
/// `feature-x` (tab `Claude Code`, agent waiting for input, then the `/side` panel `side`) and `two-agents` (two
/// idle Claude tabs). A worktree with exactly one Claude tab opens straight into it.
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
    let agents = app.descendants(matching: .any).matching(identifier: "sidebar-agents")
    XCTAssertTrue(
      agents.matching(NSPredicate(format: "label CONTAINS %@", "Claude Code is waiting for you")).firstMatch.exists)
  }

  /// The Mac's sidebar order: Pinned, then Active (by name, as the Mac sorts
  /// it), then each repository's remaining rows.
  func testSectionsFollowTheMacSidebar() {
    let pinned = app.staticTexts["pinned-section"]
    let active = app.staticTexts["active-section"]
    XCTAssertTrue(pinned.exists, "no Pinned section")
    XCTAssertTrue(active.exists, "no Active section")
    let pinnedRow = app.staticTexts["pinned-p"]
    let waiting = app.staticTexts["feature-x"]
    let working = app.staticTexts["working-y"]
    let main = app.staticTexts["main"]
    let repoHeader = app.staticTexts["repository-demo-repo"]
    XCTAssertLessThan(pinned.frame.minY, pinnedRow.frame.minY)
    XCTAssertLessThan(pinnedRow.frame.minY, active.frame.minY, "Pinned sits above Active")
    XCTAssertLessThan(active.frame.minY, waiting.frame.minY)
    XCTAssertLessThan(waiting.frame.minY, working.frame.minY, "Active is in the Mac's name order")
    XCTAssertLessThan(working.frame.minY, repoHeader.frame.minY, "hoisted rows sit above the repo section")
    XCTAssertLessThan(repoHeader.frame.minY, main.frame.minY, "main stays under its repo")
  }

  /// Badges only the Mac knows (context, PR, unread) reach the phone.
  func testRowShowsMacBadges() {
    XCTAssertTrue(app.descendants(matching: .any)["Context 72 percent used"].exists, "no context dial")
    let pullRequest = app.descendants(matching: .any)["sidebar-pull-request"]
    XCTAssertTrue(pullRequest.exists, "no PR badge")
    XCTAssertTrue(pullRequest.label.hasPrefix("#42"), "PR badge reads \(pullRequest.label)")
    XCTAssertTrue(app.descendants(matching: .any)["sidebar-unread"].exists, "no unread dot")
  }

  func testAgentTabIsListedFirst() {
    openWorktreeList("working-y")
    // Prefix match: an agent tab's label also carries its "Claude Code · Working" line.
    let agentTab = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Busy Agent")).firstMatch
    let shell = app.buttons["shell"]
    XCTAssertTrue(agentTab.waitForExistence(timeout: 5))
    XCTAssertLessThan(agentTab.frame.minY, shell.frame.minY, "the agent tab should come first")
  }

  /// Fork (quick worktree): with quick create on (the default) one tap on "+"
  /// makes a randomly named worktree, types `claude --permission-mode plan`
  /// into its first tab, and opens that tab as chat with the keyboard up.
  func testPlusStartsClaudeInPlanModeInOneTap() {
    app.buttons["New Worktree"].firstMatch.tap()
    XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 10), "chat composer never got the keyboard")
    let sent = app.descendants(matching: .any)
      .matching(NSPredicate(format: "label CONTAINS %@", "sent: claude --permission-mode plan")).firstMatch
    XCTAssertTrue(sent.waitForExistence(timeout: 5), "the start command never reached the new worktree's first tab")
  }

  /// A long press on "+" still offers the full sheet.
  func testCreateWorktreeOpensIt() {
    app.buttons["New Worktree"].firstMatch.press(forDuration: 1.0)
    let options = app.buttons["new-worktree-options"]
    XCTAssertTrue(options.waitForExistence(timeout: 5), "press and hold never offered the sheet")
    options.tap()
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
    openWorktreeList("feature-x")
    app.buttons["Archive Worktree"].tap()
    app.alerts.buttons["Archive"].tap()
    // Archived worktrees are hidden unless "Show Archived" is on.
    XCTAssertTrue(app.staticTexts["main"].waitForExistence(timeout: 5))
    XCTAssertTrue(waitForNonExistence(app.staticTexts["feature-x"], timeout: 5))
  }

  func testUnarchiveWorktree() {
    openWorktreeList("feature-x")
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

  /// One tap on a worktree with a single Claude tab opens it as chat; a
  /// question on its screen becomes buttons.
  func testClaudeTabOpensAsChatAndAnswersAQuestion() {
    app.staticTexts["feature-x"].tap()
    XCTAssertTrue(app.staticTexts["Pick a color for the theme"].waitForExistence(timeout: 10), "chat never loaded")
    let blue = app.buttons["choice-2"]
    XCTAssertTrue(blue.waitForExistence(timeout: 5), "question card missing")
    // The options would type into the open question, so they wait until it's answered.
    XCTAssertFalse(app.buttons["chat-options"].isEnabled)
    // Option descriptions come from the transcript, collapsed until asked for.
    XCTAssertFalse(app.staticTexts["choice-detail-2"].exists)
    app.buttons["choice-detail-toggle-2"].tap()
    XCTAssertTrue(app.staticTexts["choice-detail-2"].waitForExistence(timeout: 5), "description never expanded")
    blue.tap()
    XCTAssertTrue(app.staticTexts["You picked Blue"].waitForExistence(timeout: 10))
    XCTAssertFalse(app.buttons["choice-2"].exists)
    XCTAssertTrue(app.buttons["chat-options"].isEnabled)
  }

  /// A file the Mac sent with `supacode remote send` shows as a card and opens full screen.
  func testSentPhotoShowsInChatAndOpensFullScreen() {
    app.staticTexts["working-y"].tap()
    let card = app.buttons["attachment-card"]
    XCTAssertTrue(card.waitForExistence(timeout: 10), "sent photo never showed")
    XCTAssertTrue(card.label.contains("Grid screenshot"), "card label was \(card.label)")
    card.tap()
    let done = app.buttons["attachment-viewer-done"]
    XCTAssertTrue(done.waitForExistence(timeout: 10), "viewer never opened")
    XCTAssertTrue(app.navigationBars["Grid screenshot"].exists)
    XCTAssertTrue(app.buttons["Share"].exists)
    done.tap()
    XCTAssertTrue(waitForNonExistence(done, timeout: 5), "viewer didn't close")
    XCTAssertTrue(card.exists)
  }

  func testSendStopAndSwitchModeFromChat() {
    app.staticTexts["working-y"].tap()
    let stop = app.buttons["pill-stop"]
    XCTAssertTrue(stop.waitForExistence(timeout: 10), "no Stop while busy")
    // The long status line sits beside Stop, never under it (#95).
    let status = app.descendants(matching: .any)["working-indicator"]
    XCTAssertTrue(status.waitForExistence(timeout: 5), "no status line while busy")
    XCTAssertTrue(status.label.contains("Reticulating"), "status line is \(status.label)")
    XCTAssertFalse(status.frame.intersects(stop.frame), "status \(status.frame) overlaps Stop \(stop.frame)")
    stop.tap()
    XCTAssertTrue(waitForNonExistence(stop, timeout: 10), "Stop didn't interrupt")

    let composer = app.textViews["claude-composer"]
    XCTAssertTrue(composer.waitForExistence(timeout: 5))
    composer.tap()
    composer.typeText("hello there")
    app.buttons["claude-send"].tap()
    XCTAssertTrue(app.staticTexts["Echo: hello there"].waitForExistence(timeout: 10))

    let options = app.buttons["chat-options"]
    XCTAssertEqual(options.value as? String, "Accept edits")
    XCTAssertFalse(app.buttons["pill-mode"].exists, "the pill row should be gone")
    options.tap()
    menuItem("chat-options-mode", label: "Mode").tap()
    menuItem("chat-options-mode-plan", label: "Plan").tap()
    let plan = NSPredicate(format: "value == 'Plan'")
    XCTAssertEqual(
      XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: plan, object: options)], timeout: 15), .completed)
  }

  func testCompactAndClearFromTheChatOptionsMenu() {
    app.staticTexts["working-y"].tap()
    let options = app.buttons["chat-options"]
    XCTAssertTrue(options.waitForExistence(timeout: 10), "no options button")
    options.tap()
    menuItem("chat-options-compact", label: "Compact").tap()
    XCTAssertTrue(app.staticTexts["Echo: /compact"].waitForExistence(timeout: 10), "/compact never sent")

    options.tap()
    menuItem("chat-options-clear", label: "Clear…").tap()
    XCTAssertTrue(
      app.staticTexts["Runs /clear in Claude Code on the Mac. The session starts over."]
        .waitForExistence(timeout: 5), "Clear didn't ask first")
    XCTAssertFalse(app.staticTexts["Echo: /clear"].exists, "/clear ran before the confirmation")
    app.buttons["Clear"].tap()
    XCTAssertTrue(app.staticTexts["Echo: /clear"].waitForExistence(timeout: 10), "/clear never sent")
  }

  /// A menu item by identifier, or by its title where UIKit drops the identifier (submenus).
  private func menuItem(_ identifier: String, label: String) -> XCUIElement {
    let item = app.buttons.matching(NSPredicate(format: "identifier == %@ OR label == %@", identifier, label))
      .firstMatch
    XCTAssertTrue(item.waitForExistence(timeout: 5), "\(label) missing from the options menu")
    return item
  }

  /// Fork (remote upload): a screenshot copied on the phone pastes into the
  /// text box as an attachment, through the text box's own Paste.
  func testPastingAnImageIntoTheComposerAttachesIt() {
    let size = CGSize(width: 300, height: 200)
    UIPasteboard.general.image = UIGraphicsImageRenderer(size: size).image { context in
      UIColor.systemTeal.setFill()
      context.fill(CGRect(origin: .zero, size: size))
    }
    app.staticTexts["feature-x"].tap()
    let blue = app.buttons["choice-2"]
    XCTAssertTrue(blue.waitForExistence(timeout: 10), "chat never loaded")
    // Answer the open question first: pastes wait while Claude is asking.
    blue.tap()
    XCTAssertTrue(app.staticTexts["You picked Blue"].waitForExistence(timeout: 10))

    let composer = app.textViews["claude-composer"]
    XCTAssertTrue(composer.waitForExistence(timeout: 5))
    composer.tap()
    composer.press(forDuration: 1.2)
    let paste = app.menuItems["Paste"]
    XCTAssertTrue(paste.waitForExistence(timeout: 5), "the text box offers no Paste for an image")
    paste.tap()
    let chip = app.descendants(matching: .any)["attachment-chip"]
    XCTAssertTrue(chip.waitForExistence(timeout: 10), "the pasted image never became a chip")
    XCTAssertEqual(composer.value as? String ?? "", "", "the image shouldn't paste as text")
  }

  // MARK: Pager.

  func testTwoClaudeTabsOpenTheTabList() {
    app.staticTexts["two-agents"].tap()
    XCTAssertTrue(app.navigationBars["two-agents"].waitForExistence(timeout: 5), "tab list didn't open")
    XCTAssertFalse(app.buttons["Done"].exists, "a tap shouldn't guess between two Claude tabs")
  }

  /// Swiping from the chat reaches the /side panel, drawn natively.
  func testSwipeReachesTheSidePanel() {
    app.staticTexts["feature-x"].tap()
    XCTAssertTrue(app.staticTexts["Pick a color for the theme"].waitForExistence(timeout: 10), "chat never loaded")
    app.staticTexts["Pick a color for the theme"].swipeLeft()
    XCTAssertTrue(app.staticTexts["Check the phone"].waitForExistence(timeout: 10), "side panel never loaded")
    XCTAssertTrue(app.staticTexts["Picking a color"].exists, "in-progress task missing")
    XCTAssertTrue(app.descendants(matching: .any)["Context 45 percent used"].exists, "context missing")
    // Jira: the key links to the issue, with its status, summary, priority and assignee.
    // Matched by identifier alone: the iPad doesn't report the key as a link.
    XCTAssertTrue(
      app.descendants(matching: .any)["side-jira-REL-74"].waitForExistence(timeout: 5), "Jira key link missing")
    XCTAssertTrue(app.staticTexts["In Progress"].exists, "Jira status missing")
    XCTAssertTrue(app.staticTexts["Theme colors on the phone"].exists, "Jira summary missing")
    XCTAssertTrue(app.staticTexts["High · Sam Lee"].exists, "Jira priority and assignee missing")
    let shot = XCTAttachment(screenshot: app.screenshot())
    shot.name = "side-panel-jira"
    shot.lifetime = .keepAlways
    add(shot)
    // The page strip jumps back without a swipe.
    app.buttons["pager-page-Claude Code"].tap()
    XCTAssertTrue(app.staticTexts["Pick a color for the theme"].waitForExistence(timeout: 10))
    app.buttons["Done"].tap()
    XCTAssertTrue(app.navigationBars["feature-x"].waitForExistence(timeout: 5), "Done should land on the tab list")
  }

  /// Drafts the session made: unsent first with the recipient and opening
  /// line, sent ones checked off. With Safari chosen, a tap opens Safari.
  func testDraftsShowAndOpenInTheChosenPlace() {
    app.terminate()
    app.launchArguments = ["-supacode-uitest-fake", "-emailDraftOpenIn", "safari"]
    app.launch()
    app.staticTexts["feature-x"].tap()
    XCTAssertTrue(app.staticTexts["Pick a color for the theme"].waitForExistence(timeout: 10), "chat never loaded")
    app.staticTexts["Pick a color for the theme"].swipeLeft()
    let draft = app.buttons["Re: Theme colors"]
    XCTAssertTrue(draft.waitForExistence(timeout: 10), "draft row missing")
    XCTAssertTrue(app.staticTexts["Unsent"].exists, "unsent pill missing")
    XCTAssertTrue(app.staticTexts["To: paula@example.com"].exists, "recipient missing")
    XCTAssertTrue(app.staticTexts["Hi Paula, the new colors are in."].exists, "snippet missing")
    XCTAssertTrue(app.buttons["Release notes"].exists, "sent draft missing")
    XCTAssertTrue(
      app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Sent'")).firstMatch.exists, "sent state missing")
    let shot = XCTAttachment(screenshot: app.screenshot())
    shot.name = "side-panel-drafts"
    shot.lifetime = .keepAlways
    add(shot)
    draft.tap()
    let safari = XCUIApplication(bundleIdentifier: "com.apple.mobilesafari")
    XCTAssertTrue(safari.wait(for: .runningForeground, timeout: 15), "Safari never opened the draft")
    let opened = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
    opened.name = "draft-in-safari"
    opened.lifetime = .keepAlways
    add(opened)
    safari.terminate()
  }

  /// In-App Browser opens a Safari sheet over the Claude panel sheet.
  func testDraftOpensInTheInAppBrowserOverThePanel() {
    app.terminate()
    app.launchArguments = ["-supacode-uitest-fake", "-emailDraftOpenIn", "inApp"]
    app.launch()
    app.staticTexts["feature-x"].tap()
    XCTAssertTrue(app.staticTexts["Pick a color for the theme"].waitForExistence(timeout: 10), "chat never loaded")
    app.staticTexts["Pick a color for the theme"].swipeLeft()
    let draft = app.buttons["Re: Theme colors"]
    XCTAssertTrue(draft.waitForExistence(timeout: 10), "draft row missing")
    draft.tap()
    let address = app.descendants(matching: .any)
      .matching(NSPredicate(format: "label CONTAINS 'google.com' OR value CONTAINS 'google.com'")).firstMatch
    XCTAssertTrue(address.waitForExistence(timeout: 15), "in-app browser never opened Gmail")
    let opened = XCTAttachment(screenshot: app.screenshot())
    opened.name = "draft-in-app"
    opened.lifetime = .keepAlways
    add(opened)
  }

  /// The chat's Panel button opens the shared Claude panel. A tick waits
  /// while Claude is asking something, then lands once it's answered.
  func testPanelButtonOpensTheClaudePanelAndTicks() {
    app.staticTexts["feature-x"].tap()
    XCTAssertTrue(app.staticTexts["Pick a color for the theme"].waitForExistence(timeout: 10), "chat never loaded")
    app.buttons["side-panel-toggle"].tap()
    let item = app.descendants(matching: .any)["side-human-h1"]
    XCTAssertTrue(item.waitForExistence(timeout: 10), "panel never opened")
    // A sheet on iPhone; on iPad a trailing column, full height and open beside the chat.
    let grabber = app.buttons["Sheet Grabber"]
    let isSheet = grabber.waitForExistence(timeout: 2)
    // At half height Tasks and the drawer sit under the Jira and Drafts sections: open the sheet fully.
    if isSheet { dragUp(grabber) }
    XCTAssertTrue(app.staticTexts["Picking a color"].waitForExistence(timeout: 5), "in-progress task missing")
    // Files changed is a drawer, closed until tapped; context is pinned below the list.
    XCTAssertTrue(app.staticTexts["1 file changed"].waitForExistence(timeout: 5), "files drawer missing")
    XCTAssertFalse(app.staticTexts["Theme.swift"].exists, "files drawer should start closed")
    // The drawer sits low in the list, under the pinned footer: scroll it clear before tapping.
    app.staticTexts["Picking a color"].swipeUp(velocity: .slow)
    app.buttons["side-files"].tap()
    XCTAssertTrue(app.staticTexts["Theme.swift"].waitForExistence(timeout: 5), "files drawer didn't open")
    XCTAssertTrue(app.staticTexts["90k / 200k"].exists, "context footer missing")
    item.tap()
    let asking = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Claude is asking'")).firstMatch
    XCTAssertTrue(asking.waitForExistence(timeout: 10), "a tick typed into an open question")
    XCTAssertTrue(item.exists, "item closed while Claude was asking")
    // Answer the question, then tick again.
    // From full height a swipe only lowers the sheet: swipe until it's gone.
    for _ in 0..<3 where isSheet && item.exists {
      app.swipeDown(velocity: .fast)
      _ = item.waitForNonExistence(timeout: 2)
    }
    let blue = app.buttons["choice-2"]
    XCTAssertTrue(blue.waitForExistence(timeout: 5), "question card missing after closing the panel")
    blue.tap()
    XCTAssertTrue(app.staticTexts["You picked Blue"].waitForExistence(timeout: 10))
    if isSheet {
      app.buttons["side-panel-toggle"].tap()
      XCTAssertTrue(grabber.waitForExistence(timeout: 10), "panel never reopened")
      // It reopens at half height, with Your move below Jira and Drafts: open it fully again.
      dragUp(grabber)
    }
    XCTAssertTrue(item.waitForExistence(timeout: 10), "Your move item missing after reopening")
    item.tap()
    XCTAssertTrue(waitForNonExistence(item, timeout: 15), "item stayed open after the tick")
  }

  func testDetailTabOpensThePagerOnThatTab() {
    openWorktreeList("working-y")
    tab("shell").tap()
    XCTAssertTrue(app.buttons["pager-page-shell"].waitForExistence(timeout: 5), "pager never opened")
    XCTAssertTrue(app.buttons["pager-page-shell"].isSelected, "opened on the wrong page")
  }

  private func dragUp(_ grabber: XCUIElement) {
    let start = grabber.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
    start.press(forDuration: 0.1, thenDragTo: start.withOffset(CGVector(dx: 0, dy: -350)))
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

  /// A worktree with one Claude tab opens straight into it; Done reveals its tab list.
  private func openWorktreeList(_ name: String) {
    app.staticTexts[name].tap()
    let done = app.buttons["Done"]
    XCTAssertTrue(done.waitForExistence(timeout: 5), "\(name) didn't open its Claude tab")
    done.tap()
    XCTAssertTrue(app.navigationBars[name].waitForExistence(timeout: 5))
  }

  private func waitForNonExistence(_ element: XCUIElement, timeout: TimeInterval) -> Bool {
    let expectation = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: element)
    return XCTWaiter.wait(for: [expectation], timeout: timeout) == .completed
  }

  // Fork (LangGraph runs): Runs lists LangSmith runs; a run draws its graph live;
  // a node opens its summary with a way into LangSmith.
  func testLangGraphRunOpensItsGraphAndANodeSummary() {
    app.buttons["langgraph-runs"].tap()
    let run = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "devops_loop")).firstMatch
    XCTAssertTrue(run.waitForExistence(timeout: 5), "run list never loaded")
    run.tap()
    let scanner = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "pr scanner")).firstMatch
    XCTAssertTrue(scanner.waitForExistence(timeout: 5), "graph never drew")
    // Unreached nodes from the topology are drawn too.
    XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "issue router")).firstMatch.exists)
    let running = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "issue scanner")).firstMatch
    XCTAssertEqual(running.value as? String, "Running")
    attachScreenshot("langgraph-graph")
    scanner.tap()
    let timeInNode = app.descendants(matching: .any).matching(
      NSPredicate(format: "label BEGINSWITH %@", "Time in node")
    ).firstMatch
    XCTAssertTrue(timeInNode.waitForExistence(timeout: 5), "node summary never opened")
    let openInLangSmith = app.descendants(matching: .any).matching(
      NSPredicate(format: "label == %@", "Open in LangSmith")
    ).firstMatch
    XCTAssertTrue(openInLangSmith.exists)
    attachScreenshot("langgraph-node-summary")
  }

  private func attachScreenshot(_ name: String) {
    let shot = XCTAttachment(screenshot: app.screenshot())
    shot.name = name
    shot.lifetime = .keepAlways
    add(shot)
  }
}

/// The same fake Mac without `RemoteSnapshot.sidebar` (an older Mac build):
/// the companion falls back to its own Active rule.
@MainActor
final class FakeMacLegacyUITests: XCTestCase {
  func testLegacyMacStillShowsActiveByUrgency() {
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launchArguments = ["-supacode-uitest-fake", "-supacode-uitest-fake-v1"]
    app.launch()
    XCTAssertTrue(app.staticTexts["main"].waitForExistence(timeout: 10), "snapshot never loaded")
    XCTAssertFalse(app.staticTexts["pinned-section"].exists, "v1 has no Pinned section")
    let active = app.staticTexts["active-section"]
    XCTAssertTrue(active.exists)
    let waiting = app.staticTexts["feature-x"]
    let working = app.staticTexts["working-y"]
    XCTAssertLessThan(active.frame.minY, waiting.frame.minY)
    XCTAssertLessThan(waiting.frame.minY, working.frame.minY, "needs-you sorts above working")
  }

}
