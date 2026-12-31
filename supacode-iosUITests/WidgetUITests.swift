import XCTest

/// Fork (remote widget): adds the widget from the Home Screen's own gallery,
/// then taps a row. `make test-ios-widget`; skipped otherwise, since it
/// rearranges the simulator's Home Screen.
///
/// The fake Mac lives in the app's process, so the widget can't reach it: it
/// shows the rows the app cached, marked "Can't reach Mac".
@MainActor
final class WidgetUITests: XCTestCase {
  private let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")

  func testAddingTheWidgetAndTappingARowOpensThatTab() throws {
    let environment = ProcessInfo.processInfo.environment
    try XCTSkipUnless(environment["SUPACODE_WIDGET"] == "1", "Run `make test-ios-widget`")
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launchArguments = ["-supacode-uitest-fake"]
    app.launch()
    XCTAssertTrue(app.staticTexts["main"].waitForExistence(timeout: 20), "snapshot never loaded")

    XCUIDevice.shared.press(.home)
    // A fresh simulator's Maps widget asks for the location first.
    let deny = springboard.alerts.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Don'")).firstMatch
    while deny.waitForExistence(timeout: 3) { deny.tap() }
    addWidget()
    XCUIDevice.shared.press(.home)
    let row = springboard.descendants(matching: .any)
      .matching(NSPredicate(format: "label CONTAINS 'feature-x' AND label CONTAINS 'Waiting for you'")).firstMatch
    XCTAssertTrue(row.waitForExistence(timeout: 30), "no feature-x row\n\(springboard.debugDescription)")
    capture("home")
    row.tap()

    XCTAssertTrue(app.wait(for: .runningForeground, timeout: 15), "the tap didn't open the app")
    XCTAssertTrue(app.navigationBars["Claude Code"].waitForExistence(timeout: 15), "the tap didn't open the tab")
    capture("opened")
  }

  /// For a simulator that already has the widget and a real Mac to ask. The
  /// frames in SUPACODE_WIDGET_SHOTS show what a tap looks like.
  func testTappingRefresh() throws {
    try XCTSkipUnless(
      ProcessInfo.processInfo.environment["SUPACODE_WIDGET_REFRESH"] == "1", "Needs a widget that can reach a Mac")
    XCUIDevice.shared.press(.home)
    let refresh = springboard.buttons["Refresh"].firstMatch
    for _ in 0..<3 where !(refresh.waitForExistence(timeout: 2) && refresh.isHittable) { springboard.swipeLeft() }
    XCTAssertTrue(refresh.waitForExistence(timeout: 20), "no Refresh\n\(springboard.debugDescription)")
    print("REFRESH-FRAME \(refresh.frame)")
    capture("refresh-before")
    // Near its corner: it has to be easy to hit.
    refresh.coordinate(withNormalizedOffset: CGVector(dx: 0.12, dy: 0.88)).tap()
    for frame in 0..<60 { capture("refresh-\(frame)") }
    XCTAssertEqual(springboard.state, .runningForeground, "the tap opened the app instead")
  }

  private func addWidget() {
    // An empty spot low on the page; long-pressing it starts editing.
    let edit = springboard.buttons["Edit"].firstMatch
    for _ in 0..<3 where !edit.exists {
      springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.72)).press(forDuration: 2)
      _ = edit.waitForExistence(timeout: 5)
    }
    XCTAssertTrue(edit.exists, "not editing\n\(springboard.debugDescription)")
    edit.tap()
    let add = springboard.buttons["Add Widget"].firstMatch
    XCTAssertTrue(add.waitForExistence(timeout: 10), "no Add Widget\n\(springboard.debugDescription)")
    add.tap()

    let search = springboard.searchFields.firstMatch
    XCTAssertTrue(search.waitForExistence(timeout: 20), "no gallery\n\(springboard.debugDescription)")
    search.tap()
    search.typeText("Supacode")
    // Not `.icon`: the app's own Home Screen icon sits behind the gallery.
    let result = springboard.descendants(matching: .any)
      .matching(
        NSPredicate(format: "label BEGINSWITH 'Supacode Remote' AND elementType != %d", XCUIElement.ElementType.icon.rawValue)
      ).firstMatch
    XCTAssertTrue(result.waitForExistence(timeout: 20), "the widget isn't in the gallery\n\(springboard.debugDescription)")
    capture("search")
    result.tap()

    let confirm = springboard.buttons.matching(NSPredicate(format: "label CONTAINS 'Add Widget'")).firstMatch
    XCTAssertTrue(confirm.waitForExistence(timeout: 20), "no size picker\n\(springboard.debugDescription)")
    // One page per size; back to SUPACODE_WIDGET_ADD (the first, medium) to add it.
    let sizes = Int(ProcessInfo.processInfo.environment["SUPACODE_WIDGET_SIZES"] ?? "") ?? 3
    for page in 1...sizes {
      _ = springboard.staticTexts["nothing"].waitForExistence(timeout: 2)
      capture("size-\(page)")
      if page < sizes { springboard.swipeLeft() }
    }
    let chosen = Int(ProcessInfo.processInfo.environment["SUPACODE_WIDGET_ADD"] ?? "") ?? 1
    for _ in 0..<max(0, sizes - chosen) { springboard.swipeRight() }
    confirm.tap()
  }

  /// Also written to SUPACODE_WIDGET_SHOTS, a folder on the Mac running the simulator.
  private func capture(_ name: String) {
    let screenshot = XCUIScreen.main.screenshot()
    let attachment = XCTAttachment(screenshot: screenshot)
    attachment.name = name
    attachment.lifetime = .keepAlways
    add(attachment)
    if let folder = ProcessInfo.processInfo.environment["SUPACODE_WIDGET_SHOTS"], !folder.isEmpty {
      try? screenshot.pngRepresentation.write(to: URL(filePath: folder).appending(path: "\(name).png"))
    }
  }
}
