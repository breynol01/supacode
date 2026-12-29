import Foundation
import IdentifiedCollections
import SupacodeRemoteKit
import Testing

@testable import supacode

/// Fork (remote pager): the Mac side of the companion's pager, native `/side`
/// panel and notification routing.
struct RemotePagerTests {
  // MARK: Published views.

  private static func descriptor(_ kind: String, source: String = "/tmp/side.json") -> Data {
    Data(#"{"kind":"\#(kind)","source":"\#(source)"}"#.utf8)
  }

  @Test func registryKeysViewsBySurfaceWhateverTheFileNameCase() {
    let upper = UUID()
    let lower = UUID()
    let views = RemoteViewRegistry.views(
      entries: [
        ("\(upper.uuidString).json", Self.descriptor("claude-sidebar")),
        ("\(lower.uuidString.lowercased()).json", Self.descriptor("something-new")),
      ],
      fileExists: { _ in true }
    )
    #expect(views[upper] == .claudeSidebar)
    // Unknown kinds still reach the phone, which falls back to the terminal.
    #expect(views[lower] == RemoteTabView(rawValue: "something-new"))
    #expect(views[lower]?.isSupported == false)
  }

  @Test func registrySkipsStaleAndMalformedDescriptors() {
    let stale = UUID()
    let views = RemoteViewRegistry.views(
      entries: [
        ("\(stale.uuidString).json", Self.descriptor("claude-sidebar", source: "/gone.json")),
        ("not-a-uuid.json", Self.descriptor("claude-sidebar")),
        ("\(UUID().uuidString).json", Data("{".utf8)),
        ("\(UUID().uuidString).txt", Self.descriptor("claude-sidebar")),
      ],
      fileExists: { $0 != "/gone.json" }
    )
    #expect(views.isEmpty)
  }

  @Test func registryReadsTheDescriptorDirectory() throws {
    let home = FileManager.default.temporaryDirectory.appending(path: "remote-views-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: home) }
    let directory = home.appending(path: RemoteViewDescriptor.directory)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let surface = UUID()
    try Self.descriptor("claude-sidebar").write(to: directory.appending(path: "\(surface.uuidString).json"))
    #expect(RemoteViewRegistry.load(home: home, fileExists: { _ in true }) == [surface: .claudeSidebar])
    #expect(RemoteViewRegistry.load(home: home.appending(path: "missing")).isEmpty)
  }

  @Test func snapshotMarksTheTabThatPublishesAView() {
    let root = URL(fileURLWithPath: "/tmp/repo")
    let worktree = Worktree(
      id: WorktreeID("/tmp/repo"), name: "main", detail: "", workingDirectory: root, repositoryRootURL: root)
    let side = ContentID()
    let shell = ContentID()
    let paneID = PaneID()
    let sideTab = TabID()
    let layout = PaneLayout(
      tree: SplitTree(view: paneID),
      panes: [
        Pane(
          id: paneID,
          tabs: [
            TabItem(
              id: sideTab, title: "side",
              content: ContentSnapshot(id: side, state: .terminal(TerminalContentState(workingDirectory: nil)))),
            TabItem(
              id: TabID(), title: "zsh",
              content: ContentSnapshot(id: shell, state: .terminal(TerminalContentState(workingDirectory: nil)))),
          ],
          selectedTabID: sideTab
        )
      ],
      focusedPaneID: paneID
    )
    let snapshot = RemoteSnapshotBuilder.worktreeSnapshot(
      worktree,
      status: .main,
      isFocused: false,
      layout: layout,
      presence: AgentPresenceFeature.State(),
      views: [side.rawValue: .claudeSidebar]
    )
    #expect(snapshot.tabs.map(\.view) == [.claudeSidebar, nil])
  }

  @Test func tabViewRoundTripsAndOlderSnapshotsDecodeWithout() throws {
    let tab = RemoteTab(
      id: "T", title: "side", kind: .terminal, isFocused: false, surfaceID: "S", agents: [], view: .claudeSidebar)
    let data = try RemoteCoding.encoder().encode(tab)
    #expect(try RemoteCoding.decoder().decode(RemoteTab.self, from: data) == tab)
    let legacy = Data(#"{"id":"T","title":"zsh","kind":"terminal","isFocused":false,"surfaceID":"S","agents":[]}"#.utf8)
    #expect(try RemoteCoding.decoder().decode(RemoteTab.self, from: legacy).view == nil)
  }

  // MARK: Side panel.

  /// Shape of the sidebar mod's snapshot file (0.9.x), names scrubbed. Keys the
  /// phone doesn't draw (closeout, timestamps) must not break decoding.
  private static let modSnapshot = #"""
    {"sessionId":"s1","cwd":"/tmp/repo","goal":null,
     "plan":{"title":"","path":"/tmp/plan.md","text":"# Plan\n- [ ] one","status":"approved","updatedAt":1},
     "tasks":[{"id":"1","title":"Write it","status":"in_progress","activeForm":"Writing it","createdAt":1,
       "startedAt":2,"completedAt":null}],
     "jobs":[{"id":"a","kind":"agent","label":"Explore","type":"Explore","background":true,"status":"running",
       "startedAt":1,"endedAt":null}],
     "files":[{"path":"/tmp/repo/a.swift","edits":2,"added":10,"removed":3,"byAgent":false,"lastAt":1}],
     "humans":[{"id":"h1","title":"Check the phone","detail":"Pass: it shows","status":"pending","note":null,
       "createdAt":1,"closedAt":null,"closedBy":null},
       {"id":"h2","title":"Done one","detail":null,"status":"done","note":"ok","createdAt":1,"closedAt":2,
       "closedBy":"you"}],
     "closeout":{"status":"open","lanes":[],"phases":[],"links":[],"startedAt":null,"doneAt":null,"workSince":3},
     "context":{"tokens":120000,"window":200000,"percent":60,"at":1},
     "updatedAt":1796514460864}
    """#

  @Test func sidePanelDecodesTheModsSnapshot() throws {
    let panel = try RemoteCoding.decoder().decode(SidePanel.self, from: Data(Self.modSnapshot.utf8))
    #expect(panel.plan?.status == "approved")
    #expect(panel.tasks?.first?.activeForm == "Writing it")
    #expect(panel.runningJobs.map(\.label) == ["Explore"])
    #expect(panel.files?.first?.added == 10)
    #expect(panel.openHumans.map(\.id) == ["h1"])
    #expect(panel.context?.percent == 60)
    #expect(try RemoteCoding.decoder().decode(SidePanel.self, from: Data("{}".utf8)) == SidePanel())
  }

  // MARK: Notification payloads.

  @Test func presencePushCarriesTheSurfaceThatFinished() {
    let surface = UUID()
    let alert = RemotePushClient.alert(
      for: .finished,
      update: RemotePushClient.SurfaceUpdate(
        surfaceID: surface, activity: .idle, agentName: "Claude Code",
        worktreeID: "%2Frepo", worktreeName: "feature", repositoryName: "repo")
    )
    #expect(alert.payload == RemotePushPayload(kind: .finished, worktreeID: "%2Frepo", surfaceID: surface.uuidString))
    #expect(alert.title == "repo › feature")
    #expect(alert.body == "Claude Code finished.")
  }

  @Test func terminalNotificationPushCarriesItsSurface() {
    let surface = UUID()
    let alert = RemotePushClient.alert(
      for: RemotePushClient.TerminalNotification(
        surfaceID: surface, title: "Done", body: "Build passed", worktreeID: "%2Frepo", worktreeName: "feature")
    )
    #expect(
      alert.payload == RemotePushPayload(kind: .notification, worktreeID: "%2Frepo", surfaceID: surface.uuidString))
    #expect(alert.title == "feature: Done")
  }
}
