import UIKit
import XCTest

/// End-to-end against this Mac over localhost SSH: real sshd, real CLI, real
/// Supacode. Skipped unless SUPACODE_LIVE=1 (`make test-ios-live`).
///
/// Needs: Remote Login on, the simulator's key in ~/.ssh/authorized_keys, and
/// the app's host config pointing at 127.0.0.1. Creates a `uitest-*` worktree
/// in SUPACODE_LIVE_REPO (default: the first repository) and archives it.
@MainActor
final class LiveMacSmokeTests: XCTestCase {
  private var app: XCUIApplication!

  override func setUp() async throws {
    let environment = ProcessInfo.processInfo.environment
    try XCTSkipUnless(environment["SUPACODE_LIVE"] == "1", "Live smoke test: run `make test-ios-live`")
    continueAfterFailure = false
    app = XCUIApplication()
    app.launchArguments = ["-supacode-uitest"]
    app.launch()
    // A device asks for Local Network access on the first LAN connection.
    let allow = XCUIApplication(bundleIdentifier: "com.apple.springboard").alerts.buttons["Allow"]
    if allow.waitForExistence(timeout: 5) { allow.tap() }
  }

  func testCreateWorktreeSendLineAttachArchive() throws {
    let environment = ProcessInfo.processInfo.environment
    let stamp = Int(Date().timeIntervalSince1970)
    let branch = "uitest-\(stamp)"
    // The Makefile passes the marker path and checks it on the Mac afterwards,
    // which also works from a physical device that can't see the Mac's disk.
    let marker = ProcessInfo.processInfo.environment["SUPACODE_LIVE_MARKER"] ?? "/tmp/sc-uitest-\(stamp)"

    // 1. Connect and create a worktree.
    let newWorktree =
      if let repo = environment["SUPACODE_LIVE_REPO"], !repo.isEmpty {
        app.buttons["new-worktree-\(repo)"]
      } else {
        app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'new-worktree-'")).firstMatch
      }
    XCTAssertTrue(newWorktree.waitForExistence(timeout: 30), "never connected to the Mac")
    // A tap on "+" quick-creates a randomly named worktree; press and hold
    // offers the sheet that takes a branch name.
    newWorktree.press(forDuration: 1.0)
    let options = app.buttons["new-worktree-options"]
    XCTAssertTrue(options.waitForExistence(timeout: 5), "press and hold never offered the sheet")
    options.tap()
    let branchField = app.textFields["Branch name (blank for a random name)"]
    XCTAssertTrue(branchField.waitForExistence(timeout: 5))
    branchField.tap()
    branchField.typeText(branch)
    app.buttons["Create"].tap()
    XCTAssertTrue(app.navigationBars[branch].waitForExistence(timeout: 60), "worktree wasn't created")

    // 2. Send a line to the worktree's first tab; the command runs on the Mac.
    // Prefix match: a tab focused on the Mac appends "Focused on the Mac" to its label.
    let firstTab = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "\(branch) 1")).firstMatch
    XCTAssertTrue(firstTab.waitForExistence(timeout: 30), "first tab never appeared")
    firstTab.press(forDuration: 1.0)
    app.buttons["Send a Line…"].tap()
    let field = app.alerts.textFields.firstMatch
    XCTAssertTrue(field.waitForExistence(timeout: 5))
    field.typeText("touch \(marker)")
    app.alerts.buttons["Send"].tap()
    #if targetEnvironment(simulator)
      // Simulator processes share the Mac's filesystem, so the marker is visible here.
      let created = expectation(
        for: NSPredicate { _, _ in FileManager.default.fileExists(atPath: marker) }, evaluatedWith: nil)
      wait(for: [created], timeout: 20)
    #endif

    // 3. Attach to the tab's live session, then detach.
    firstTab.tap()
    let done = app.buttons["Done"]
    XCTAssertTrue(done.waitForExistence(timeout: 10), "terminal never opened")
    XCTAssertTrue(app.staticTexts["Attaching…"].waitForNonExistence(timeout: 20), "attach never finished")
    XCTAssertFalse(app.staticTexts["Detached"].exists, "attach failed")
    // Type with the software keyboard up, as on a phone: Done was once ignored then.
    // On a device the system keyboard is out of process, so it isn't in `app.keyboards`;
    // the terminal's accessory bar ("hide keyboard") only shows while the keyboard is up.
    let keyboardUp = NSPredicate { [app] _, _ in
      app.keyboards.firstMatch.exists || app.buttons["hide keyboard"].exists
    }
    let keyboard = XCTNSPredicateExpectation(predicate: keyboardUp, object: nil)
    XCTAssertEqual(XCTWaiter.wait(for: [keyboard], timeout: 10), .completed, "keyboard never appeared")
    app.typeText("echo uitest\n")
    done.tap()
    XCTAssertTrue(app.buttons["Archive Worktree"].waitForExistence(timeout: 10), "Done didn't dismiss")

    // 4. Clean up: archive it.
    app.buttons["Archive Worktree"].tap()
    app.alerts.buttons["Archive"].tap()
    XCTAssertTrue(app.navigationBars[branch].waitForNonExistence(timeout: 30), "archive didn't finish")
  }

  /// A "Your move" tap in a tab's `/side` panel ticks the item on the Mac.
  /// Runs only with SUPACODE_LIVE_HUMAN (`make test-ios-live-human`): the
  /// agent creates a throwaway item, the test taps it, and the Mac-side panel
  /// file must then say "done". SUPACODE_LIVE_WORKTREE names the worktree.
  func testYourMoveTapTicksTheItemOnTheMac() throws {
    let environment = ProcessInfo.processInfo.environment
    let human = environment["SUPACODE_LIVE_HUMAN"] ?? ""
    try XCTSkipIf(human.isEmpty, "Needs a throwaway item: run `make test-ios-live-human`")
    let worktree = try XCTUnwrap(environment["SUPACODE_LIVE_WORKTREE"], "no worktree")
    let worktreeRow = app.staticTexts[worktree]
    XCTAssertTrue(worktreeRow.waitForExistence(timeout: 30), "never connected, or no worktree \(worktree)")
    worktreeRow.tap()
    let item = app.descendants(matching: .any)["side-human-\(human)"]
    // The pager opens on the worktree's Claude tab; the panel is a page away.
    for _ in 0..<6 where !item.waitForExistence(timeout: 4) {
      app.swipeLeft()
    }
    XCTAssertTrue(item.waitForExistence(timeout: 10), "panel item \(human) never showed")
    item.tap()
    XCTAssertTrue(item.waitForNonExistence(timeout: 30), "item stayed open")
    XCTAssertFalse(
      app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "running in this tab")).firstMatch.exists,
      "tick failed")
    #if targetEnvironment(simulator)
      if let panelFile = environment["SUPACODE_LIVE_PANEL_FILE"] {
        let ticked = expectation(
          for: NSPredicate { _, _ in
            guard let data = FileManager.default.contents(atPath: panelFile),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let humans = json["humans"] as? [[String: Any]]
            else { return false }
            return humans.contains { $0["id"] as? String == human && $0["status"] as? String == "done" }
          }, evaluatedWith: nil)
        wait(for: [ticked], timeout: 20)
      }
    #endif
  }

  /// A tall "Review your answers" page (several questions) shows its Submit
  /// card, and tapping it submits. Runs only with SUPACODE_LIVE_REVIEW_TAB, the
  /// title of a scratch tab whose Claude session sits on that page
  /// (`make test-ios-live-review`).
  func testTallReviewPageCanBeSubmitted() throws {
    let environment = ProcessInfo.processInfo.environment
    let tabTitle = environment["SUPACODE_LIVE_REVIEW_TAB"] ?? ""
    try XCTSkipIf(tabTitle.isEmpty, "Needs a scratch tab on a review page: run `make test-ios-live-review`")
    let worktree = try XCTUnwrap(environment["SUPACODE_LIVE_WORKTREE"], "no worktree")
    let worktreeRow = app.staticTexts[worktree]
    XCTAssertTrue(worktreeRow.waitForExistence(timeout: 30), "never connected, or no worktree \(worktree)")
    worktreeRow.tap()
    // The row opens either the tab list or the pager, depending on the worktree.
    let page = app.buttons["pager-page-\(tabTitle)"]
    let listRow = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", tabTitle)).firstMatch
    let either = XCTNSPredicateExpectation(
      predicate: NSPredicate { _, _ in page.exists || listRow.exists }, object: nil)
    XCTAssertEqual(XCTWaiter.wait(for: [either], timeout: 15), .completed, "no page or row for \(tabTitle)")
    if page.exists { page.tap() } else { listRow.tap() }
    let submit = app.buttons["choice-1"]
    XCTAssertTrue(submit.waitForExistence(timeout: 20), "no Submit card on the review page")
    XCTAssertTrue(submit.label.contains("Submit answers"), "first choice is \(submit.label)")
    XCTAssertTrue(app.buttons["choice-2"].label.contains("Cancel"))
    submit.tap()
    XCTAssertTrue(submit.waitForNonExistence(timeout: 20), "the review card stayed after Submit")
  }

  /// A choice tapped after "Type something else" answers the question instead
  /// of being typed into the free-text field as a digit. Runs only with
  /// SUPACODE_LIVE_QUESTION_TAB, the title of a scratch tab whose Claude session
  /// sits on a two-question prompt (Color: Red/Green/Blue, then Size:
  /// Small/Large) (`make test-ios-live-question`).
  func testAChoiceAfterTypeSomethingElseAnswersTheQuestion() throws {
    let environment = ProcessInfo.processInfo.environment
    let tabTitle = environment["SUPACODE_LIVE_QUESTION_TAB"] ?? ""
    try XCTSkipIf(tabTitle.isEmpty, "Needs a scratch tab on a question: run `make test-ios-live-question`")
    let worktree = try XCTUnwrap(environment["SUPACODE_LIVE_WORKTREE"], "no worktree")
    let worktreeRow = app.staticTexts[worktree]
    XCTAssertTrue(worktreeRow.waitForExistence(timeout: 30), "never connected, or no worktree \(worktree)")
    worktreeRow.tap()
    let page = app.buttons["pager-page-\(tabTitle)"]
    let listRow = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", tabTitle)).firstMatch
    let either = XCTNSPredicateExpectation(
      predicate: NSPredicate { _, _ in page.exists || listRow.exists }, object: nil)
    XCTAssertEqual(XCTWaiter.wait(for: [either], timeout: 15), .completed, "no page or row for \(tabTitle)")
    if page.exists { page.tap() } else { listRow.tap() }

    let typeSomething = app.buttons["choice-4"]
    XCTAssertTrue(typeSomething.waitForExistence(timeout: 20), "no Color question card")
    XCTAssertTrue(typeSomething.label.lowercased().contains("type something"), "choice 4 is \(typeSomething.label)")
    typeSomething.tap()
    // Let the Mac put the row into text entry ("enter to submit") and the phone see it.
    sleep(4)
    let green = app.buttons["choice-2"]
    XCTAssertTrue(green.waitForExistence(timeout: 10), "Green is gone after Type something else")
    green.tap()

    let small = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'choice-' AND label CONTAINS 'Small'"))
      .firstMatch
    XCTAssertTrue(small.waitForExistence(timeout: 20), "Size question never came up: the tap didn't answer Color")
  }

  /// A tall plan scrolls to its last line with the Respond bar on screen the
  /// whole way, and a choice from it answers the Mac. Runs only with
  /// SUPACODE_LIVE_PLAN_TAB, the title of a scratch tab whose Claude session sits
  /// on a plan approval for a plan ending "Fixture step 60" (`make test-ios-live-plan`).
  func testATallPlanKeepsRespondOnScreenAndAnswers() throws {
    let environment = ProcessInfo.processInfo.environment
    let tabTitle = environment["SUPACODE_LIVE_PLAN_TAB"] ?? ""
    try XCTSkipIf(tabTitle.isEmpty, "Needs a scratch tab on a plan: run `make test-ios-live-plan`")
    let worktree = try XCTUnwrap(environment["SUPACODE_LIVE_WORKTREE"], "no worktree")
    let worktreeRow = app.staticTexts[worktree]
    XCTAssertTrue(worktreeRow.waitForExistence(timeout: 30), "never connected, or no worktree \(worktree)")
    worktreeRow.tap()
    let page = app.buttons["pager-page-\(tabTitle)"]
    let listRow = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", tabTitle)).firstMatch
    let either = XCTNSPredicateExpectation(
      predicate: NSPredicate { _, _ in page.exists || listRow.exists }, object: nil)
    XCTAssertEqual(XCTWaiter.wait(for: [either], timeout: 15), .completed, "no page or row for \(tabTitle)")
    if page.exists { page.tap() } else { listRow.tap() }

    let review = app.buttons["choice-review-plan"]
    XCTAssertTrue(review.waitForExistence(timeout: 20), "no Review plan button")
    review.tap()
    // The sheet's own identifier overrides the button's, so match its label.
    let respond = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Respond'")).firstMatch
    XCTAssertTrue(respond.waitForExistence(timeout: 10), "the plan sheet has no Respond bar")
    let last = app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'Fixture step 60'")).firstMatch
    var swipes = 0
    while !(last.exists && last.isHittable) && swipes < 25 {
      XCTAssertTrue(respond.isHittable, "Respond scrolled off screen after \(swipes) swipes")
      app.swipeUp()
      swipes += 1
    }
    XCTAssertTrue(last.isHittable, "never reached the plan's last line")
    XCTAssertGreaterThan(swipes, 0, "the plan fit on one screen, so this proves nothing")
    XCTAssertTrue(respond.isHittable, "Respond is off screen at the end of the plan")
    let shot = XCTAttachment(screenshot: app.screenshot())
    shot.name = "plan-end"
    shot.lifetime = .keepAlways
    add(shot)

    respond.tap()
    let approve = app.buttons.matching(NSPredicate(format: "label CONTAINS 'manually'")).firstMatch
    XCTAssertTrue(approve.waitForExistence(timeout: 10), "no 'manually approve' option")
    approve.tap()
    XCTAssertTrue(review.waitForNonExistence(timeout: 20), "the plan prompt stayed after answering")
  }

  /// Fork (remote upload): an image pasted into a scratch Claude tab's composer
  /// uploads to the tab's inbox on the Mac and goes out as a path under the
  /// prompt. Runs only with SUPACODE_LIVE_ATTACH_TAB, the title of a scratch tab
  /// with an idle Claude session (`make test-ios-live-attach`).
  func testAttachedImageReachesTheMacAsAReadablePath() throws {
    let environment = ProcessInfo.processInfo.environment
    let tabTitle = environment["SUPACODE_LIVE_ATTACH_TAB"] ?? ""
    try XCTSkipIf(tabTitle.isEmpty, "Needs a scratch Claude tab: run `make test-ios-live-attach`")
    let worktree = try XCTUnwrap(environment["SUPACODE_LIVE_WORKTREE"], "no worktree")
    let started = Date()

    // The fixture: a generated image on the (simulator-wide) clipboard.
    let size = CGSize(width: 600, height: 400)
    UIPasteboard.general.image = UIGraphicsImageRenderer(size: size).image { context in
      UIColor.systemTeal.setFill()
      context.fill(CGRect(origin: .zero, size: size))
      UIColor.systemOrange.setFill()
      context.fill(CGRect(x: 0, y: 0, width: 300, height: 400))
    }

    let worktreeRow = app.staticTexts[worktree]
    XCTAssertTrue(worktreeRow.waitForExistence(timeout: 30), "never connected, or no worktree \(worktree)")
    worktreeRow.tap()
    let page = app.buttons["pager-page-\(tabTitle)"]
    let listRow = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", tabTitle)).firstMatch
    let either = XCTNSPredicateExpectation(
      predicate: NSPredicate { _, _ in page.exists || listRow.exists }, object: nil)
    XCTAssertEqual(XCTWaiter.wait(for: [either], timeout: 15), .completed, "no page or row for \(tabTitle)")
    if page.exists { page.tap() } else { listRow.tap() }

    let attach = app.descendants(matching: .any)["claude-attach"]
    XCTAssertTrue(attach.waitForExistence(timeout: 20), "no attach button in the composer")
    attach.tap()
    let paste = app.buttons["attach-paste"]
    XCTAssertTrue(paste.waitForExistence(timeout: 5), "no Paste in the attach menu")
    paste.tap()
    // Reading another app's clipboard asks once.
    let allowPaste = XCUIApplication(bundleIdentifier: "com.apple.springboard").buttons["Allow Paste"]
    if allowPaste.waitForExistence(timeout: 5) { allowPaste.tap() }
    let chip = app.descendants(matching: .any)["attachment-chip"]
    XCTAssertTrue(chip.waitForExistence(timeout: 20), "the pasted image never became a chip")

    let composer = app.descendants(matching: .any)["claude-composer"]
    composer.tap()
    composer.typeText("uitest: reply with the one word OK")
    app.buttons["claude-send"].tap()

    // The chip leaves only once the upload finished and the prompt was typed.
    XCTAssertTrue(chip.waitForNonExistence(timeout: 60), "the upload never finished")
    // Claude Code either keeps the inbox path (a sent-attachment card) or turns
    // the image into "[Image #N]", which the chat shows as a photo note (#93).
    let card = app.buttons["sent-attachment-card"]
    let photoNote = app.staticTexts.matching(NSPredicate(format: "label CONTAINS '1 photo'")).firstMatch
    let echoed = XCTNSPredicateExpectation(
      predicate: NSPredicate { _, _ in card.exists || photoNote.exists }, object: nil)
    XCTAssertEqual(XCTWaiter.wait(for: [echoed], timeout: 30), .completed, "the sent photo never showed in the chat")
    let tag = app.staticTexts.matching(NSPredicate(format: "label CONTAINS '[Image #'")).firstMatch
    XCTAssertFalse(tag.exists, "the chat shows Claude Code's image tag: \(tag.label)")
    XCTAssertFalse(app.descendants(matching: .any)["attachment-error"].exists, "the upload failed")
    #if targetEnvironment(simulator)
      // Simulator processes share the Mac's filesystem: the file is in the inbox, whole.
      if let inbox = environment["SUPACODE_LIVE_INBOX"] {
        let landed = expectation(
          for: NSPredicate { _, _ in
            guard let files = FileManager.default.enumerator(atPath: inbox) else { return false }
            for case let name as String in files where !(name as NSString).lastPathComponent.hasPrefix(".") {
              let path = (inbox as NSString).appendingPathComponent(name)
              let modified = (try? FileManager.default.attributesOfItem(atPath: path))?[.modificationDate] as? Date
              if let modified, modified >= started, UIImage(contentsOfFile: path) != nil { return true }
            }
            return false
          }, evaluatedWith: nil)
        wait(for: [landed], timeout: 20)
      }
    #endif
  }
}
