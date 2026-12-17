import ComposableArchitecture
import DependenciesTestSupport
import Foundation
import IdentifiedCollections
import Sharing
import Testing

@testable import SupacodeSettingsShared
@testable import supacode

/// Fork (sidebar recents): the Recents section derived from the worktree MRU,
/// its persistence in `sidebar.json`, and the reducer wiring that keeps both
/// current on selection.
@MainActor
struct SidebarRecentsTests {
  private let repoRoot = URL(fileURLWithPath: "/tmp/repo")

  private func makeWorktree(_ name: String) -> Worktree {
    Worktree(
      id: WorktreeID("/tmp/repo/\(name)"),
      name: name,
      detail: "",
      workingDirectory: URL(fileURLWithPath: "/tmp/repo/\(name)"),
      repositoryRootURL: repoRoot
    )
  }

  private func makeRepository(_ worktrees: [Worktree]) -> Repository {
    let main = Worktree(
      id: WorktreeID(repoRoot.path(percentEncoded: false)),
      name: "main",
      detail: "",
      workingDirectory: repoRoot,
      repositoryRootURL: repoRoot
    )
    return Repository(
      id: RepositoryID(repoRoot.path(percentEncoded: false)),
      rootURL: repoRoot,
      name: "repo",
      worktrees: IdentifiedArray(uniqueElements: [main] + worktrees)
    )
  }

  private func makeState(_ worktrees: [Worktree]) -> RepositoriesFeature.State {
    var state = RepositoriesFeature.State(reconciledRepositories: [makeRepository(worktrees)])
    state.isInitialLoadComplete = true
    return state
  }

  private func recentIDs(in structure: SidebarStructure) -> [Worktree.ID]? {
    structure.sections.compactMap { section -> [Worktree.ID]? in
      if case .highlight(.recent, let ids) = section { return ids }
      return nil
    }.first
  }

  private func repositoryRowIDs(in structure: SidebarStructure) -> [Worktree.ID] {
    structure.sections.flatMap { section -> [Worktree.ID] in
      if case .repository(_, let groups) = section { return groups.flatMap(\.rowIDs) }
      return []
    }
  }

  // MARK: - Structure.

  @Test func recentsListTheMRUInOrderWithoutTheSelectedWorktree() {
    let alpha = makeWorktree("alpha")
    let bravo = makeWorktree("bravo")
    let charlie = makeWorktree("charlie")
    var state = makeState([alpha, bravo, charlie])
    state.selection = .worktree(charlie.id)
    state.worktreeMRU = [charlie.id, alpha.id, bravo.id]

    let structure = state.computeSidebarStructure(groupPinned: true, groupActive: true, groupRecent: true)

    #expect(recentIDs(in: structure) == [alpha.id, bravo.id])
  }

  @Test func recentsAreNotHoistedOutOfTheirRepositorySection() {
    let alpha = makeWorktree("alpha")
    let bravo = makeWorktree("bravo")
    var state = makeState([alpha, bravo])
    state.selection = .worktree(bravo.id)
    state.worktreeMRU = [bravo.id, alpha.id]

    let structure = state.computeSidebarStructure(groupPinned: true, groupActive: true, groupRecent: true)

    #expect(recentIDs(in: structure) == [alpha.id])
    #expect(!structure.hoistedRowIDs.contains(alpha.id))
    #expect(repositoryRowIDs(in: structure).contains(alpha.id))
    #expect(structure.hotkeySlots.map(\.id).filter { $0 == alpha.id }.count == 1)
    // The shortcut row still gets its `repo · worktree` tag.
    #expect(structure.repositoryHighlightByID[RepositoryID(repoRoot.path(percentEncoded: false))] != nil)
    #expect(structure.hoistSummaryByRepositoryID.isEmpty)
  }

  @Test func recentsSectionIsAbsentWhenToggledOff() {
    let alpha = makeWorktree("alpha")
    let bravo = makeWorktree("bravo")
    var state = makeState([alpha, bravo])
    state.selection = .worktree(bravo.id)
    state.worktreeMRU = [bravo.id, alpha.id]

    let structure = state.computeSidebarStructure(groupPinned: true, groupActive: true)

    #expect(recentIDs(in: structure) == nil)
    #expect(structure.repositoryHighlightByID.isEmpty)
  }

  @Test func recentsSectionIsAbsentWhenOnlyTheSelectedWorktreeIsRecent() {
    let alpha = makeWorktree("alpha")
    var state = makeState([alpha])
    state.selection = .worktree(alpha.id)
    state.worktreeMRU = [alpha.id]

    let structure = state.computeSidebarStructure(groupPinned: true, groupActive: true, groupRecent: true)

    #expect(recentIDs(in: structure) == nil)
  }

  @Test func recentsAreCappedAtTheRowLimit() {
    let worktrees = (0..<8).map { makeWorktree("wt-\($0)") }
    var state = makeState(worktrees)
    state.worktreeMRU = worktrees.map(\.id)

    let structure = state.computeSidebarStructure(groupPinned: true, groupActive: true, groupRecent: true)

    #expect(SidebarStructure.recentRowLimit == 5)
    #expect(recentIDs(in: structure) == Array(worktrees.map(\.id).prefix(5)))
  }

  @Test func recentsSkipRowsThePinnedSectionAlreadyShows() {
    let alpha = makeWorktree("alpha")
    let bravo = makeWorktree("bravo")
    var state = makeState([alpha, bravo])
    let repositoryID = RepositoryID(repoRoot.path(percentEncoded: false))
    state.$sidebar.withLock { $0.pin(worktree: alpha.id, in: repositoryID) }
    state.reconcileSidebarForTesting()
    state.worktreeMRU = [alpha.id, bravo.id]

    let grouped = state.computeSidebarStructure(groupPinned: true, groupActive: false, groupRecent: true)
    #expect(recentIDs(in: grouped) == [bravo.id])

    // With Pinned ungrouped the pinned row is not near the top, so it stays a recent.
    let ungrouped = state.computeSidebarStructure(groupPinned: false, groupActive: false, groupRecent: true)
    #expect(recentIDs(in: ungrouped) == [alpha.id, bravo.id])
  }

  @Test func recentsSkipIDsWithNoLiveRow() {
    let alpha = makeWorktree("alpha")
    var state = makeState([alpha])
    state.worktreeMRU = [WorktreeID("/tmp/repo/gone"), alpha.id]

    let structure = state.computeSidebarStructure(groupPinned: true, groupActive: true, groupRecent: true)

    #expect(recentIDs(in: structure) == [alpha.id])
  }

  @Test func recentsFollowPinnedAndActiveAndPrecedeRepositories() {
    let alpha = makeWorktree("alpha")
    let bravo = makeWorktree("bravo")
    let charlie = makeWorktree("charlie")
    var state = makeState([alpha, bravo, charlie])
    let repositoryID = RepositoryID(repoRoot.path(percentEncoded: false))
    state.$sidebar.withLock { $0.pin(worktree: alpha.id, in: repositoryID) }
    state.reconcileSidebarForTesting()
    state.sidebarItems[id: bravo.id]?.runningScripts.append(.init(id: UUID(), tint: .blue))
    state.worktreeMRU = [charlie.id]

    let structure = state.computeSidebarStructure(groupPinned: true, groupActive: true, groupRecent: true)

    let expected: [SidebarStructure.Section] = [
      .highlight(kind: .pinned, rowIDs: [alpha.id]),
      .highlight(kind: .active, rowIDs: [bravo.id]),
      .highlight(kind: .recent, rowIDs: [charlie.id]),
    ]
    #expect(Array(structure.sections.prefix(3)) == expected)
  }

  // MARK: - Persistence.

  @Test func sidebarStateRoundTripsRecentWorktreeIDs() throws {
    let original = SidebarState(recentWorktreeIDs: ["/tmp/repo/a", "/tmp/repo/b"])

    let decoded = try JSONDecoder().decode(SidebarState.self, from: JSONEncoder().encode(original))

    #expect(decoded.recentWorktreeIDs == ["/tmp/repo/a", "/tmp/repo/b"])
    #expect(decoded == original)
  }

  @Test func sidebarStateOmitsRecentsKeyWhenEmpty() throws {
    let json = String(bytes: try JSONEncoder().encode(SidebarState()), encoding: .utf8) ?? ""
    #expect(!json.contains("recentWorktreeIDs"))
  }

  @Test func sidebarStateWithoutRecentsKeyDecodesEmpty() throws {
    let decoded = try JSONDecoder().decode(
      SidebarState.self,
      from: Data(#"{ "schemaVersion": 1, "sections": {} }"#.utf8)
    )
    #expect(decoded.recentWorktreeIDs.isEmpty)
  }

  @Test func sidebarStateDropsMalformedRecentsWithoutLosingTheLayout() throws {
    let decoded = try JSONDecoder().decode(
      SidebarState.self,
      from: Data(#"{ "schemaVersion": 1, "recentWorktreeIDs": 7 }"#.utf8)
    )
    #expect(decoded.schemaVersion == 1)
    #expect(decoded.recentWorktreeIDs.isEmpty)
  }

  @Test func sidebarStateCapsRecentWorktreeIDs() {
    let ids = (0..<30).map { WorktreeID("/tmp/repo/wt-\($0)") }
    let state = SidebarState(recentWorktreeIDs: ids)
    #expect(state.recentWorktreeIDs == Array(ids.prefix(SidebarState.recentWorktreeLimit)))
  }

  @Test func selectionPersistsRecentsWhileTheSectionIsShown() {
    withDependencies {
      $0.defaultAppStorage = .inMemory
    } operation: {
      @Shared(.sidebarGroupRecentRows) var groupRecent
      $groupRecent.withLock { $0 = true }
      let alpha = makeWorktree("alpha")
      let bravo = makeWorktree("bravo")
      var state = makeState([alpha, bravo])

      state.setSingleWorktreeSelection(alpha.id)
      state.setSingleWorktreeSelection(bravo.id)

      #expect(state.sidebar.recentWorktreeIDs == [bravo.id, alpha.id])
    }
  }

  @Test func selectionDoesNotTouchSidebarFileWhileTheSectionIsHidden() {
    withDependencies {
      $0.defaultAppStorage = .inMemory
    } operation: {
      let alpha = makeWorktree("alpha")
      var state = makeState([alpha])

      state.setSingleWorktreeSelection(alpha.id)

      #expect(state.worktreeMRU == [alpha.id])
      #expect(state.sidebar.recentWorktreeIDs.isEmpty)
    }
  }

  @Test func removingAWorktreePrunesPersistedRecents() {
    withDependencies {
      $0.defaultAppStorage = .inMemory
    } operation: {
      @Shared(.sidebarGroupRecentRows) var groupRecent
      $groupRecent.withLock { $0 = true }
      let alpha = makeWorktree("alpha")
      let bravo = makeWorktree("bravo")
      var state = makeState([alpha, bravo])
      state.setSingleWorktreeSelection(alpha.id)
      state.setSingleWorktreeSelection(bravo.id)

      state.removeWorktree(alpha.id, repositoryID: RepositoryID(repoRoot.path(percentEncoded: false)))

      #expect(state.sidebar.recentWorktreeIDs == [bravo.id])
    }
  }

  @Test func relaunchRestoresTheMRUFromSidebarFile() {
    let alpha = makeWorktree("alpha")
    let bravo = makeWorktree("bravo")
    var state = makeState([alpha, bravo])
    state.$sidebar.withLock { $0.recentWorktreeIDs = [bravo.id, alpha.id] }

    state.restoreWorktreeMRUFromSidebar()

    #expect(state.worktreeMRU == [bravo.id, alpha.id])
  }

  @Test func restoreLeavesALiveMRUAlone() {
    let alpha = makeWorktree("alpha")
    let bravo = makeWorktree("bravo")
    var state = makeState([alpha, bravo])
    state.worktreeMRU = [alpha.id]
    state.$sidebar.withLock { $0.recentWorktreeIDs = [bravo.id] }

    state.restoreWorktreeMRUFromSidebar()

    #expect(state.worktreeMRU == [alpha.id])
  }

  // MARK: - Reducer.

  @Test func selectWorktreeRebuildsRecentsAndPersistsThem() async {
    await withDependencies {
      $0.defaultAppStorage = .inMemory
    } operation: {
      @Shared(.sidebarGroupRecentRows) var groupRecent
      $groupRecent.withLock { $0 = true }
      let alpha = makeWorktree("alpha")
      let bravo = makeWorktree("bravo")
      var initialState = makeState([alpha, bravo])
      initialState.selection = .worktree(alpha.id)
      initialState.sidebarSelectedWorktreeIDs = [alpha.id]
      initialState.worktreeMRU = [alpha.id]
      initialState.applyCacheRecomputes(.all)
      let store = TestStore(initialState: initialState) {
        RepositoriesFeature()
      }

      await store.send(.selectWorktree(bravo.id)) {
        $0.selection = .worktree(bravo.id)
        $0.sidebarSelectedWorktreeIDs = [bravo.id]
        $0.worktreeHistoryBackStack = [alpha.id]
        $0.worktreeMRU = [bravo.id, alpha.id]
        $0.$sidebar.withLock { $0.recentWorktreeIDs = [bravo.id, alpha.id] }
        $0.applyPostReduceCacheRecomputes([.selectedWorktreeSlice, .sidebarSelectionSlice, .sidebarRecents])
      }
      await store.receive(\.delegate.selectedWorktreeChanged)

      #expect(recentIDs(in: store.state.sidebarStructure) == [alpha.id])
    }
  }

  @Test func recentsToggleRebuildsTheStructureAndStartsPersisting() async {
    await withDependencies {
      $0.defaultAppStorage = .inMemory
    } operation: {
      @Shared(.sidebarGroupRecentRows) var groupRecent
      let alpha = makeWorktree("alpha")
      let bravo = makeWorktree("bravo")
      var initialState = makeState([alpha, bravo])
      initialState.selection = .worktree(bravo.id)
      initialState.worktreeMRU = [bravo.id, alpha.id]
      initialState.applyCacheRecomputes(.all)
      #expect(recentIDs(in: initialState.sidebarStructure) == nil)
      let store = TestStore(initialState: initialState) {
        RepositoriesFeature()
      }

      $groupRecent.withLock { $0 = true }
      await store.send(.sidebarGroupingTogglesChanged) {
        $0.$sidebar.withLock { $0.recentWorktreeIDs = [bravo.id, alpha.id] }
        $0.applyPostReduceCacheRecomputes(.sidebarStructure)
      }

      #expect(recentIDs(in: store.state.sidebarStructure) == [alpha.id])
    }
  }
}
