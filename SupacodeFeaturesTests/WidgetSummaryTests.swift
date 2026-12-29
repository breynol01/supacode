import Foundation
import SupacodeRemoteKit
import Testing

/// Fork (remote widget): the widget's rows and links. Synthetic data only.
struct WidgetSummaryTests {
  nonisolated static let now = Date(timeIntervalSince1970: 10_000)

  static func tab(_ surface: String, _ activity: RemoteAgent.Activity?, since: Date? = nil) -> RemoteTab {
    RemoteTab(
      id: "t-\(surface)", title: "claude", kind: .terminal, isFocused: false, surfaceID: surface,
      agents: activity.map { [RemoteAgent(agent: "claude", displayName: "Claude Code", activity: $0)] } ?? [],
      since: since)
  }

  static func worktree(_ name: String, _ status: RemoteWorktree.Status, _ tabs: [RemoteTab] = []) -> RemoteWorktree {
    RemoteWorktree(
      id: "%2Frepo%2F\(name)", name: name, detail: "", status: status, isFocused: false, isMissing: false,
      agents: tabs.flatMap(\.agents), isWorking: false, hasError: false, backgroundCommands: [], tabs: tabs)
  }

  static func snapshot(
    _ worktrees: [RemoteWorktree], sidebar: SidebarPresentation? = nil, staleSince: Date? = nil
  ) -> RemoteSnapshot {
    RemoteSnapshot(
      hostName: "Test Mac", generatedAt: now,
      repositories: [
        RemoteRepository(
          id: "%2Frepo", name: "repo", path: "/repo", remoteHost: nil, isGitRepository: true, worktrees: worktrees)
      ],
      sidebar: sidebar, staleSince: staleSince)
  }

  @Test func ordersNeedsYouThenYourTurnThenWorkingThenPinned() {
    let summary = WidgetSummary(
      snapshot: Self.snapshot([
        Self.worktree("no-agent", .pinned, [Self.tab("N", nil)]),
        Self.worktree("done-unknown", .pinned, [Self.tab("P", .idle)]),
        Self.worktree("done-old", .unpinned, [Self.tab("O", .idle, since: Self.now - 9_000)]),
        Self.worktree("busy", .unpinned, [Self.tab("B", .busy, since: Self.now - 900)]),
        Self.worktree("fresh", .unpinned, [Self.tab("F", .awaitingInput, since: Self.now - 60)]),
        Self.worktree("failed", .unpinned, [Self.tab("E", .error, since: Self.now - 600)]),
        Self.worktree("before-launch", .unpinned, [Self.tab("L", .awaitingInput)]),
        Self.worktree("done-new", .unpinned, [Self.tab("Q", .idle, since: Self.now - 30)]),
        Self.worktree("old", .archived, [Self.tab("A", .awaitingInput)]),
      ]))
    #expect(summary.rows.map(\.title) == [
        "before-launch", "failed", "fresh", "done-new", "done-old", "done-unknown", "busy", "no-agent",
      ])
    #expect(summary.rows.map(\.state) == [
        .waiting, .error, .waiting, .yourTurn, .yourTurn, .yourTurn, .working, .idle,
      ])
    #expect(summary.needsYouCount == 3)
    #expect(summary.yourTurnCount == 3)
    #expect(summary.workingCount == 1)
  }

  @Test func eachAgentTabGetsARowAndLinksToItself() {
    let summary = WidgetSummary(
      snapshot: Self.snapshot([
        Self.worktree(
          "feature", .pinned, [Self.tab("1", .compacting), Self.tab("2", .awaitingInput), Self.tab("3", .idle)])
      ]))
    #expect(summary.rows.map(\.surfaceID) == ["2", "3", "1"])
    #expect(summary.rows[0].link == .open(worktreeID: "%2Frepo%2Ffeature", surfaceID: "2"))
  }

  @Test func idlePinnedOpensTheWorktree() {
    let summary = WidgetSummary(snapshot: Self.snapshot([Self.worktree("backlog", .pinned)]))
    #expect(summary.rows.map(\.link) == [.open(worktreeID: "%2Frepo%2Fbacklog", surfaceID: nil)])
  }

  @Test func rowsCarryTheSidebarsDetails() {
    let id = "%2Frepo%2Ffeature"
    let sidebar = SidebarPresentation(
      sections: [.pinned(rowIDs: [id])],
      rows: [
        id: SidebarRowPresentation(
          id: id, repositoryID: "%2Frepo", title: "Nice title", isPinned: true,
          pullRequest: .init(text: "#12", review: nil), context: .init(percent: 62), unreadCount: 2)
      ])
    let row = WidgetSummary(
      snapshot: Self.snapshot([Self.worktree("feature", .main, [Self.tab("1", .busy)])], sidebar: sidebar)
    ).rows[0]
    #expect(row.title == "Nice title")
    #expect(row.repositoryName == "repo")
    #expect(row.pullRequest == "#12")
    #expect(row.contextPercent == 62)
    #expect(row.unreadCount == 2)
    #expect(row.isPinned)
  }

  @Test func overflowCountsWhatDoesNotFit() {
    let summary = WidgetSummary(
      snapshot: Self.snapshot((1...5).map { Self.worktree("w\($0)", .pinned) }))
    #expect(summary.fitting(3).rows.count == 3)
    #expect(summary.fitting(3).overflow == 2)
    #expect(summary.fitting(9).overflow == 0)
  }

  @Test func ageIsWhenTheMacBuiltTheData() {
    #expect(WidgetSummary(snapshot: Self.snapshot([])).updatedAt == Self.now)
    #expect(WidgetSummary(snapshot: Self.snapshot([], staleSince: Self.now - 300)).updatedAt == Self.now - 300)
  }

  @Test func timeAloneIsNotAChange() {
    let first = WidgetSummary(snapshot: Self.snapshot([Self.worktree("a", .pinned)]))
    var second = first
    second.updatedAt += 60
    #expect(second.showsSame(as: first))
    #expect(!second.showsSame(as: nil))
    second.rows = []
    #expect(!second.showsSame(as: first))
  }

  // MARK: Wire.

  @Test func sinceSurvivesAndIsOptional() throws {
    let snapshot = Self.snapshot([Self.worktree("a", .pinned, [Self.tab("1", .busy, since: Self.now)])])
    let decoded = try RemoteCoding.decoder().decode(
      RemoteSnapshot.self, from: RemoteCoding.encoder().encode(snapshot))
    #expect(decoded == snapshot)
    // A Mac before revision 5.
    let old = #"{"agents":[],"id":"t","isFocused":false,"kind":"terminal","surfaceID":"s","title":"x"}"#
    #expect(try RemoteCoding.decoder().decode(RemoteTab.self, from: Data(old.utf8)).since == nil)
  }

  // MARK: Links.

  @Test(arguments: [
    RemoteDeepLink.share, .list,
    .open(worktreeID: "%2FUsers%2Fme%2Frepo%20a&b%2B", surfaceID: "S-1"),
    .open(worktreeID: "%2Frepo", surfaceID: nil),
  ])
  func linksRoundTrip(_ link: RemoteDeepLink) {
    #expect(RemoteDeepLink(url: link.url) == link)
  }

  @Test(arguments: ["https://open?worktree=a", "supacode-remote://open", "supacode-remote://open?worktree=", "supacode-remote://x"])
  func otherLinksAreIgnored(_ text: String) throws {
    #expect(RemoteDeepLink(url: try #require(URL(string: text))) == nil)
  }

  // MARK: Store.

  @Test func storeWritesOnlyChangesAndReadsBack() throws {
    let root = FileManager.default.temporaryDirectory.appending(path: "widget-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: root) }
    let store = RemoteWidgetStore(root: root)
    #expect(store.read(String.self, from: .registration) == nil)
    #expect(try store.write("aa", to: .registration))
    #expect(try !store.write("aa", to: .registration))
    #expect(store.read(String.self, from: .registration) == "aa")
    store.remove(.registration)
    #expect(store.read(String.self, from: .registration) == nil)
  }
}
