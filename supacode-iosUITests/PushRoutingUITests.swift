import XCTest

/// Notification tap → that tab's terminal, without APNs: `make test-ios-push`
/// sends local pushes with `xcrun simctl push` while this runs against the fake
/// Mac. Skipped unless SUPACODE_PUSH=1. Real APNs delivery is out of scope.
@MainActor
final class PushRoutingUITests: XCTestCase {
  func testTappingAPushOpensThatTabsTerminal() throws {
    try XCTSkipUnless(ProcessInfo.processInfo.environment["SUPACODE_PUSH"] == "1", "Run `make test-ios-push`")
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launchArguments = ["-supacode-uitest-fake", "-supacode-uitest-push"]
    app.launch()

    // First launch asks for notification permission.
    let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
    let allow = springboard.alerts.buttons["Allow"]
    if allow.waitForExistence(timeout: 5) { allow.tap() }
    XCTAssertTrue(app.staticTexts["main"].waitForExistence(timeout: 10))

    // The Makefile pushes "Claude Code is waiting" for feature-x every few seconds.
    let banner = springboard.otherElements["Notification"].descendants(matching: .any)
      .matching(NSPredicate(format: "label CONTAINS 'Claude Code'")).firstMatch
    XCTAssertTrue(banner.waitForExistence(timeout: 60), "no notification banner arrived")
    banner.tap()

    // The push names feature-x's agent tab, so its terminal opens.
    XCTAssertTrue(app.buttons["Done"].waitForExistence(timeout: 10), "tap didn't open the terminal")
    XCTAssertTrue(app.navigationBars["Claude Code"].exists)
  }
}
