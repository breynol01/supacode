import ComposableArchitecture
import ConcurrencyExtras
import Foundation
import IdentifiedCollections
import Observation
import OrderedCollections
import SupacodeRemoteKit
import SupacodeUI
import Testing

@testable import SupacodeSettingsShared
@testable import supacode

/// Fork (shared sidebar): the guardrails that keep the Mac sidebar and
/// Supacode Remote drawing the same rows from `SidebarRowPresentation`.
@MainActor
struct SharedSidebarPresentationTests {
  // MARK: - Fixtures.

  static func row(kind: SidebarItemFeature.State.Kind = .gitWorktree) -> SidebarItemFeature.State {
    var row = SidebarItemFeature.State(
      // No slash, so `subtitle` feeds the display name (see `SidebarDisplayName`).
      id: SidebarItemID("wt-feature"),
      repositoryID: "/tmp/repo",
      kind: kind,
      name: "feature",
      branchName: "feature",
      subtitle: nil,
      workingDirectory: URL(fileURLWithPath: "/tmp/repo/wt-feature"),
      repositoryAccent: nil,
      isMainWorktree: false,
      isPinned: false,
      hasMergedBadge: false
    )
    // The unread dot shows with no per-surface counts yet, so a count change is visible.
    row.hasUnseenNotifications = true
    return row
  }

  nonisolated static func pullRequest(number: Int = 7, branch: String = "feature") -> ForgePullRequest {
    ForgePullRequest(
      number: number, title: "PR", state: .open, additions: 0, deletions: 0, isDraft: false,
      reviewDecision: "APPROVED", mergeable: nil, mergeStateStatus: nil, updatedAt: nil, mergedAt: nil,
      url: "https://example.com/pull/\(number)", headRefName: branch, baseRefName: "main", commitsCount: 0,
      authorLogin: nil, statusCheckRollup: nil, mergeQueueEntry: nil
    )
  }

  // MARK: - Coverage.

  /// Stored fields of `SidebarItemFeature.State` that a row does not draw.
  /// A field belongs here only with a reason; anything the Mac row shows goes
  /// in `displayMutations` instead, so Supacode Remote shows it too.
  nonisolated static let nonDisplayFields: [String: String] = [
    "id": "identity: encoded into the row id",
    "repositoryID": "identity: encoded into the row's repository id",
    "kind": "identity: drives isFolder (let; covered by the folder host case)",
    "name": "the title comes from the id, subtitle and branch, not the worktree name",
    "workingDirectory": "actions only",
    "workingDirectoryPath": "actions only",
    "isAttached": "gates branch actions only",
    "repositoryAccent": "the repository tint reaches rows through the highlight tag",
    "hasMergedBadge": "drives the merged-archive policy, not the row",
    "pullRequestBranchAtQueryTime": "query bookkeeping",
    "surfaceIDs": "terminal bookkeeping",
    "hasTerminalProjection": "terminal bookkeeping",
    "notifications": "popover content on the Mac; the row draws unreadCount",
    "isDragging": "drag bookkeeping (placement.showsPullRequestInfo covers its effect)",
    "shouldFocusTerminal": "focus bookkeeping",
  ]

  /// One mutation per displayed field; each must change `rowPresentation()`.
  nonisolated static let displayMutations:
    [String: (useFolder: Bool, mutate: @MainActor @Sendable (inout SidebarItemFeature.State) -> Void)] = [
      "branchName": (false, { $0.branchName = "other" }),
      "subtitle": (false, { $0.subtitle = "/tmp/repo/elsewhere" }),
      "isMainWorktree": (false, { $0.isMainWorktree = true }),
      "isPinned": (false, { $0.isPinned = true }),
      "isMissing": (false, { $0.isMissing = true }),
      "host": (true, { $0.host = RemoteHost(alias: "box", username: "dev") }),
      "customTitle": (false, { $0.customTitle = "Renamed" }),
      "customTint": (false, { $0.customTint = .purple }),
      "role": (false, { $0.role = "backlog" }),
      "lifecycle": (false, { $0.lifecycle = .archiving }),
      "addedLines": (false, { $0.addedLines = 3 }),
      "removedLines": (false, { $0.removedLines = 2 }),
      "pullRequest": (false, { $0.pullRequest = Self.pullRequest() }),
      "runningScripts": (false, { $0.runningScripts = [.init(id: UUID(), tint: .green)] }),
      "agentSnapshot": (
        false, { $0.agentSnapshot = .init(agents: [.init(agent: .claude, activity: .busy)], isWorking: true) }
      ),
      "contextUsedPercent": (false, { $0.contextUsedPercent = 72 }),
      "isProgressBusy": (false, { $0.isProgressBusy = true }),
      "hasUnseenNotifications": (false, { $0.hasUnseenNotifications = false }),
      "allTabsDormant": (false, { $0.allTabsDormant = true }),
      "unseenSurfaces": (false, { $0.unseenSurfaces = [.init(id: UUID(), count: 3)] }),
    ]

  /// Fails when `SidebarItemFeature.State` gains a field (upstream or fork)
  /// that nobody classified. Display fields must reach the presentation, which
  /// is how a Mac row feature automatically reaches Supacode Remote.
  @Test func everyRowFieldIsClassified() {
    let labels = Mirror(reflecting: Self.row()).children.compactMap(\.label)
      .filter { !$0.hasPrefix("_$") }
      .map { $0.hasPrefix("_") ? String($0.dropFirst()) : $0 }
    let classified = Set(Self.nonDisplayFields.keys).union(Self.displayMutations.keys)
    let unclassified = labels.filter { !classified.contains($0) }
    #expect(
      unclassified.isEmpty,
      """
      New SidebarItemFeature.State fields \(unclassified): add each to `displayMutations` (and map it in \
      SidebarItemFeature+Presentation.swift) or to `nonDisplayFields` with a reason.
      """
    )
    let stale = classified.subtracting(labels)
    #expect(stale.isEmpty, "Classified fields that no longer exist: \(stale.sorted())")
  }

  nonisolated static var displayFieldNames: [String] { displayMutations.keys.sorted() }

  @Test(arguments: SharedSidebarPresentationTests.displayFieldNames)
  func displayFieldChangesThePresentation(field: String) throws {
    let entry = try #require(Self.displayMutations[field])
    var row = Self.row(kind: entry.useFolder ? .folder : .gitWorktree)
    let before = row.rowPresentation()
    entry.mutate(&row)
    #expect(row.rowPresentation() != before, "\(field) changed but the shared row didn't")
  }

  /// Drag and focus bookkeeping must not invalidate a row that draws its
  /// presentation; otherwise every drag tick redraws the sidebar.
  @Test func presentationIgnoresBookkeepingForObservation() {
    var row = Self.row()
    let fired = LockIsolated(false)
    withObservationTracking {
      _ = row.rowPresentation()
    } onChange: {
      fired.setValue(true)
    }
    row.isDragging = true
    row.shouldFocusTerminal = true
    row.surfaceIDs = [UUID()]
    #expect(!fired.value)
    row.contextUsedPercent = 40
    #expect(fired.value)
  }

  @Test func rowCarriesTheMacBadges() {
    var row = Self.row()
    row.pullRequest = Self.pullRequest(number: 12)
    row.contextUsedPercent = 72
    row.unseenSurfaces = [.init(id: UUID(), count: 2), .init(id: UUID(), count: 1)]
    row.agentSnapshot = .init(
      agents: [.init(agent: .claude, activity: .awaitingInput)], backgroundCommands: ["npm run dev"])
    let presentation = row.rowPresentation()
    #expect(presentation.pullRequest == .init(text: "#12", review: .approved))
    #expect(presentation.pullRequestIcon == .open)
    #expect(presentation.context?.level == .elevated)
    #expect(presentation.unreadCount == 3)
    #expect(presentation.agents.map(\.assetName) == ["claude-code-mark"])
    #expect(presentation.backgroundCommands == ["npm run dev"])
    #expect(row.rowPresentation(.init(showsPullRequestInfo: false)).pullRequest == nil)
  }

  // MARK: - Structure parity.

  private struct Fixture {
    var state: RepositoriesFeature.State
    var pinnedID: Worktree.ID
    var plainID: Worktree.ID
  }

  private func makeState() -> Fixture {
    let root = URL(fileURLWithPath: "/tmp/repo")
    let main = Worktree(
      id: WorktreeID("/tmp/repo"), name: "main", detail: "", workingDirectory: root, repositoryRootURL: root)
    let pinned = Worktree(
      id: WorktreeID("/tmp/repo/pinned"), name: "pinned", detail: "",
      workingDirectory: URL(fileURLWithPath: "/tmp/repo/pinned"), repositoryRootURL: root)
    let plain = Worktree(
      id: WorktreeID("/tmp/repo/plain"), name: "plain", detail: "",
      workingDirectory: URL(fileURLWithPath: "/tmp/repo/plain"), repositoryRootURL: root)
    let repository = Repository(
      id: RepositoryID("/tmp/repo"), rootURL: root, name: "repo",
      worktrees: IdentifiedArray(uniqueElements: [main, pinned, plain]))
    var state = RepositoriesFeature.State(reconciledRepositories: [repository])
    state.isInitialLoadComplete = true
    state.$sidebar.withLock { sidebar in
      var section = sidebar.sections[repository.id] ?? .init()
      var bucket = section.buckets[.pinned] ?? .init()
      bucket.items[pinned.id] = .init()
      section.buckets[.pinned] = bucket
      section.buckets[.unpinned]?.items.removeValue(forKey: pinned.id)
      sidebar.sections[repository.id] = section
    }
    state.reconcileSidebarForTesting()
    return Fixture(state: state, pinnedID: pinned.id, plainID: plain.id)
  }

  @Test func presentationMatchesTheMacStructureWithForcedHoists() {
    let fixture = makeState()
    let (state, pinnedID, plainID) = (fixture.state, fixture.pinnedID, fixture.plainID)
    let presentation = state.sidebarPresentation()
    let structure = state.computeSidebarStructure(groupPinned: true, groupActive: true)
    let macOrder = structure.sections.flatMap { section -> [Worktree.ID] in
      switch section {
      case .highlight(_, let ids): ids
      case .repository(_, let groups): groups.flatMap(\.rowIDs)
      case .folder(_, let rowID): [rowID]
      default: []
      }
    }
    #expect(presentation.orderedRowIDs == macOrder.map { WorktreeStatusQueryResponse.encoded(id: $0.rawValue) })

    let encodedPinned = WorktreeStatusQueryResponse.encoded(id: pinnedID.rawValue)
    #expect(presentation.sections.first == .pinned(rowIDs: [encodedPinned]))
    guard case .repository(let repository) = presentation.sections.last else {
      Issue.record("expected a repository section last")
      return
    }
    #expect(repository.hoistedPinnedCount == 1)
    #expect(repository.rowIDs.contains(WorktreeStatusQueryResponse.encoded(id: plainID.rawValue)))
    #expect(!repository.rowIDs.contains(encodedPinned))
    // Highlight rows carry the repository tag, like the Mac's Pinned section.
    if case .highlight(let repo, _, _, _) = presentation.rows[encodedPinned]?.subtitle {
      #expect(repo == "repo")
    } else {
      Issue.record("pinned row should carry the highlight subtitle")
    }
  }

  @Test func snapshotCarriesTheSidebar() {
    let state = makeState().state
    let snapshot = RemoteSnapshotBuilder.build(
      repositories: state,
      presence: AgentPresenceFeature.State(),
      layout: { _ in nil },
      hostName: "Mac",
      now: Date(timeIntervalSince1970: 0)
    )
    #expect(snapshot.protocolRevision == RemoteProtocol.revision)
    #expect(snapshot.sidebar == state.sidebarPresentation())
    #expect(snapshot.protocolVersion == 1)
  }

  // MARK: - Wire compatibility.

  /// What an already-installed (revision 1) companion decodes. Frozen: do not
  /// add fields here.
  private struct LegacySnapshotV1: Decodable {
    var protocolVersion: Int
    var hostName: String
    var generatedAt: Date
    var repositories: [RemoteRepository]
  }

  static let fullPresentation = SidebarPresentation(
    sections: [
      .pinned(rowIDs: ["a"]),
      .active(rowIDs: ["b"]),
      .repositoryGroup(name: "Work", isCollapsed: true, repositoryIDs: ["r"]),
      .repository(
        .init(id: "r", title: "Repo", tint: .custom("#A1B2C3"), hostLabel: "dev@box", isGitRepository: true, rowIDs: [])
      ),
    ],
    rows: [
      "a": SidebarRowPresentation(
        id: "a", repositoryID: "r", title: "a",
        subtitle: .highlight(repo: "Repo", repoTint: .teal, trail: "a", hostLabel: nil),
        accent: .pinned, tint: .orange, isPinned: true, lifecycle: .pending, pullRequestIcon: .queued,
        checks: .inProgress, pullRequest: .init(text: "#3", review: .changesRequested),
        diff: .init(added: 1, removed: 2), context: .init(percent: 90),
        agents: [.init(agentID: "codex", displayName: "Codex", assetName: "codex-mark", activity: .compacting)],
        backgroundCommands: ["sleep 1"], runningScriptTints: [.blue, .custom("#FFFFFF")], unreadCount: 4
      ),
      "b": SidebarRowPresentation(id: "b", repositoryID: "r", title: "b"),
    ]
  )

  @Test func presentationRoundTrips() throws {
    let data = try RemoteCoding.encoder().encode(Self.fullPresentation)
    #expect(try RemoteCoding.decoder().decode(SidebarPresentation.self, from: data) == Self.fullPresentation)
  }

  @Test func installedCompanionsStillDecodeNewSnapshots() throws {
    let snapshot = RemoteSnapshot(
      hostName: "Mac", generatedAt: Date(timeIntervalSince1970: 0), repositories: [], sidebar: Self.fullPresentation)
    let data = try RemoteCoding.encoder().encode(snapshot)
    let legacy = try RemoteCoding.decoder().decode(LegacySnapshotV1.self, from: data)
    #expect(legacy.protocolVersion == 1)
    #expect(legacy.hostName == "Mac")
  }

  @Test func newCompanionsDecodeSnapshotsFromOlderMacs() throws {
    let json = #"{"generatedAt":"1970-01-01T00:00:00Z","hostName":"Mac","protocolVersion":1,"repositories":[]}"#
    let snapshot = try RemoteCoding.decoder().decode(RemoteSnapshot.self, from: Data(json.utf8))
    #expect(snapshot.sidebar == nil)
    #expect(snapshot.protocolRevision == nil)
  }

  // MARK: - Assets.

  /// Every image the shared components draw resolves in the Mac app, and the
  /// iOS catalog has a copy. A new agent upstream fails this until both do.
  @Test func sharedAssetsExistInBothHostCatalogs() {
    let names = SkillAgent.allCases.map(\.assetName) + SidebarAssets.gitGlyphNames
    let iosCatalog = URL(fileURLWithPath: #filePath)
      .deletingLastPathComponent().deletingLastPathComponent()
      .appending(path: "supacode-ios/Resources/Assets.xcassets")
    for name in names {
      #expect(SidebarAssets.exists(name), "\(name) missing from the Mac asset catalog")
      let imageset = iosCatalog.appending(path: "\(name).imageset")
      #expect(FileManager.default.fileExists(atPath: imageset.path), "\(name) missing from the iOS asset catalog")
    }
  }
}
