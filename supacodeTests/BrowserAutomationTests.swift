import AppKit
import Foundation
import IdentifiedCollections
import Testing

@testable import supacode

struct BrowserAutomationTests {
  private static let home = WorktreeID("/tmp/repo/home")
  private static let other = WorktreeID("/tmp/repo/other")

  private static func terminalTab(_ contentID: ContentID = ContentID()) -> TabItem {
    TabItem(
      id: TabID(),
      title: "zsh",
      content: ContentSnapshot(id: contentID, state: .terminal(TerminalContentState(workingDirectory: nil))))
  }

  private static func browserTab(_ contentID: ContentID = ContentID(), url: String = "https://example.com/")
    -> TabItem
  {
    TabItem(
      id: TabID(),
      title: "Example",
      content: ContentSnapshot(id: contentID, state: .browser(BrowserContentState(url: URL(string: url)))))
  }

  private static func layout(_ tabs: [TabItem]) -> PaneLayout {
    PaneLayout(panes: [Pane(id: PaneID(), tabs: IdentifiedArray(uniqueElements: tabs))])
  }

  // MARK: - Listing.

  @Test func targetsListOnlyBrowserTabs() {
    let browserID = ContentID()
    let terminal = Self.terminalTab()
    let browser = Self.browserTab(browserID, url: "https://example.com/docs")
    let layout = Self.layout([terminal, browser])

    let targets = BrowserAutomation.targets(in: layout)

    #expect(targets.map(\.contentID) == [browserID])
    #expect(targets.first?.tabID == browser.id)
    #expect(targets.first?.persistedURL == URL(string: "https://example.com/docs"))
    #expect(targets.first?.title == "Example")
    // The terminal tab is the pane's selected one, so the browser isn't focused.
    #expect(targets.first?.isFocused == false)
  }

  @Test func targetIsFocusedWhenSelectedInTheFocusedPane() {
    let browser = Self.browserTab()
    let pane = Pane(id: PaneID(), tabs: [Self.terminalTab(), browser], selectedTabID: browser.id)
    let targets = BrowserAutomation.targets(in: PaneLayout(panes: [pane]))
    #expect(targets.first?.isFocused == true)
  }

  // MARK: - Target resolution.

  @Test func soleBrowserIsTheDefaultTarget() throws {
    let browserID = ContentID()
    let layout = Self.layout([Self.terminalTab(), Self.browserTab(browserID)])
    let target = try BrowserAutomation.target(token: nil, in: layout)
    #expect(target.contentID == browserID)
  }

  @Test func explicitTokenPicksAmongSeveralBrowsers() throws {
    let first = ContentID()
    let second = ContentID()
    let layout = Self.layout([Self.browserTab(first), Self.browserTab(second)])
    let target = try BrowserAutomation.target(token: second.rawValue.uuidString.lowercased(), in: layout)
    #expect(target.contentID == second)
  }

  @Test func severalBrowsersWithoutATokenAreAmbiguous() {
    let layout = Self.layout([Self.browserTab(), Self.browserTab()])
    #expect(throws: BrowserAutomation.Failure.ambiguousPane(count: 2)) {
      try BrowserAutomation.target(token: nil, in: layout)
    }
  }

  @Test func worktreeWithoutABrowserFails() {
    let layout = Self.layout([Self.terminalTab()])
    #expect(throws: BrowserAutomation.Failure.noBrowserPane) {
      try BrowserAutomation.target(token: nil, in: layout)
    }
  }

  @Test func unknownOrNonBrowserTokensFail() {
    let terminalID = ContentID()
    let layout = Self.layout([Self.terminalTab(terminalID), Self.browserTab()])
    #expect(throws: BrowserAutomation.Failure.paneNotFound("nope")) {
      try BrowserAutomation.target(token: "nope", in: layout)
    }
    let terminalToken = terminalID.rawValue.uuidString
    #expect(throws: BrowserAutomation.Failure.paneNotFound(terminalToken)) {
      try BrowserAutomation.target(token: terminalToken, in: layout)
    }
  }

  // MARK: - Worktree scope.

  @Test func callerSurfaceScopesToItsOwnWorktree() throws {
    let callerSurface = ContentID()
    let homeLayout = Self.layout([Self.terminalTab(callerSurface), Self.browserTab()])
    let layouts = [Self.home: homeLayout, Self.other: Self.layout([Self.browserTab()])]

    let scoped = try BrowserAutomation.scopedLayout(
      params: [BrowserAutomation.Param.surfaceID: callerSurface.rawValue.uuidString], layouts: layouts)

    #expect(scoped == homeLayout)
  }

  @Test func paneInAnotherWorktreeIsRejected() throws {
    let callerSurface = ContentID()
    let foreignBrowser = ContentID()
    let layouts = [
      Self.home: Self.layout([Self.terminalTab(callerSurface), Self.browserTab()]),
      Self.other: Self.layout([Self.browserTab(foreignBrowser)]),
    ]
    let scoped = try BrowserAutomation.scopedLayout(
      params: [BrowserAutomation.Param.surfaceID: callerSurface.rawValue.uuidString], layouts: layouts)
    let token = foreignBrowser.rawValue.uuidString

    #expect(throws: BrowserAutomation.Failure.paneNotFound(token)) {
      try BrowserAutomation.target(token: token, in: scoped)
    }
  }

  @Test func explicitWorktreeIsPercentDecodedAndWinsOverTheSurface() throws {
    let callerSurface = ContentID()
    let otherLayout = Self.layout([Self.browserTab()])
    let layouts = [
      Self.home: Self.layout([Self.terminalTab(callerSurface)]),
      Self.other: otherLayout,
    ]

    let scoped = try BrowserAutomation.scopedLayout(
      params: [
        BrowserAutomation.Param.worktreeID: "%2Ftmp%2Frepo%2Fother",
        BrowserAutomation.Param.surfaceID: callerSurface.rawValue.uuidString,
      ],
      layouts: layouts)

    #expect(scoped == otherLayout)
  }

  @Test func scopeFailuresAreTyped() {
    let layouts = [Self.home: Self.layout([Self.terminalTab()])]
    #expect(throws: BrowserAutomation.Failure.missingScope) {
      try BrowserAutomation.scopedLayout(params: [:], layouts: layouts)
    }
    #expect(throws: BrowserAutomation.Failure.callerNotFound) {
      try BrowserAutomation.scopedLayout(
        params: [BrowserAutomation.Param.surfaceID: UUID().uuidString], layouts: layouts)
    }
    #expect(throws: BrowserAutomation.Failure.callerNotFound) {
      try BrowserAutomation.scopedLayout(
        params: [BrowserAutomation.Param.surfaceID: "not-a-uuid"], layouts: layouts)
    }
    #expect(throws: BrowserAutomation.Failure.worktreeNotFound("%2Fmissing")) {
      try BrowserAutomation.scopedLayout(
        params: [BrowserAutomation.Param.worktreeID: "%2Fmissing"], layouts: layouts)
    }
  }

  // MARK: - Request gating.

  @MainActor
  @Test func handlerClaimsOnlyBrowserQueries() {
    #expect(BrowserAutomation.Query.all.count == 7)
    for query in BrowserAutomation.Query.all {
      #expect(BrowserQueryHandler.handles(query))
    }
    #expect(!BrowserQueryHandler.handles("panes"))
    #expect(!BrowserQueryHandler.handles("remoteSnapshot"))
  }

  @Test func evaluateNeedsTheOptIn() throws {
    #expect(throws: BrowserAutomation.Failure.evaluateDisabled) {
      try BrowserAutomation.authorize(BrowserAutomation.Query.evaluate, evaluateAllowed: false)
    }
    try BrowserAutomation.authorize(BrowserAutomation.Query.evaluate, evaluateAllowed: true)
    try BrowserAutomation.authorize(BrowserAutomation.Query.text, evaluateAllowed: false)
    try BrowserAutomation.authorize(BrowserAutomation.Query.navigate, evaluateAllowed: false)
  }

  @Test func navigationURLResolvesLikeTheAddressBar() throws {
    #expect(
      try BrowserAutomation.navigationURL("https://example.com/a?b=1") == URL(string: "https://example.com/a?b=1"))
    #expect(try BrowserAutomation.navigationURL("example.com") == URL(string: "https://example.com"))
    #expect(throws: BrowserAutomation.Failure.invalidURL("")) {
      try BrowserAutomation.navigationURL(nil)
    }
    #expect(throws: BrowserAutomation.Failure.invalidURL("  ")) {
      try BrowserAutomation.navigationURL("  ")
    }
  }

  @Test func evaluateResultEncodesAsJSON() throws {
    #expect(try BrowserAutomation.encodeResult(nil) == "null")
    #expect(try BrowserAutomation.encodeResult("hi") == #""hi""#)
    #expect(try BrowserAutomation.encodeResult(3) == "3")
    #expect(try BrowserAutomation.encodeResult(["a": 1]) == #"{"a":1}"#)
    #expect(try BrowserAutomation.encodeResult("https://example.com/") == #""https://example.com/""#)
    #expect(throws: BrowserAutomation.Failure.unencodableResult) {
      try BrowserAutomation.encodeResult(Date())
    }
  }

  @Test func failuresExplainThemselves() {
    #expect(BrowserAutomation.Failure.paneNotFound("abc").message.contains("abc"))
    #expect(BrowserAutomation.Failure.paneNotFound("abc").message.contains("this worktree"))
    #expect(BrowserAutomation.Failure.ambiguousPane(count: 3).message.contains("3 browser panes"))
    #expect(BrowserAutomation.Failure.evaluateDisabled.message.contains(BrowserAutomation.allowEvaluateKey))
  }

  @Test func pngDataRendersACGImageBackedSnapshot() throws {
    let context = try #require(
      CGContext(
        data: nil, width: 4, height: 3, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    context.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: 4, height: 3))
    let image = NSImage(cgImage: try #require(context.makeImage()), size: NSSize(width: 4, height: 3))
    let png = try #require(BrowserAutomation.pngData(from: image))
    #expect(png.prefix(8) == Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]))
    let decoded = try #require(NSBitmapImageRep(data: png))
    #expect(decoded.pixelsWide == 4 && decoded.pixelsHigh == 3)
  }

  @Test func pngDataIsNilForAnEmptyImage() {
    #expect(BrowserAutomation.pngData(from: NSImage()) == nil)
  }
}
