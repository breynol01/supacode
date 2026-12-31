import ComposableArchitecture
import Foundation
import SupacodeFeatures
import SupacodeRemoteKit
import Testing

@testable import SupacodeRemote

@MainActor
struct RemoteAppFeatureTests {
  nonisolated static let tab = RemoteTab(
    id: "00000000-0000-0000-0000-0000000000A1",
    title: "claude",
    kind: .terminal,
    isFocused: true,
    surfaceID: "00000000-0000-0000-0000-0000000000B1",
    agents: []
  )

  nonisolated static func snapshot(tabs: [RemoteTab] = [tab], status: RemoteWorktree.Status = .pinned) -> RemoteSnapshot
  {
    RemoteSnapshot(
      hostName: "Test Mac",
      generatedAt: Date(timeIntervalSince1970: 0),
      repositories: [
        RemoteRepository(
          id: "%2Frepo", name: "repo", path: "/repo", remoteHost: nil, isGitRepository: true,
          worktrees: [
            RemoteWorktree(
              id: "%2Frepo%2Ffeature", name: "feature", detail: "", status: status, isFocused: false,
              isMissing: false,
              agents: [RemoteAgent(agent: "claude", displayName: "Claude Code", activity: .awaitingInput)],
              isWorking: false, hasError: false, backgroundCommands: [], tabs: tabs
            )
          ]
        )
      ]
    )
  }

  nonisolated static var host: HostConfig {
    var host = HostConfig()
    host.hostname = "mac.example.ts.net"
    host.username = "dev"
    host.cliPath = "supacode"
    return host
  }

  @Test func snapshotSuccessMarksConnectedAndRegistersPush() async {
    let commands = LockIsolated<[String]>([])
    let store = TestStore(initialState: RemoteAppFeature.State()) {
      RemoteAppFeature()
    } withDependencies: {
      $0.remoteClient.snapshot = { _ in Self.snapshot() }
      $0.remoteClient.run = { command, _ in
        commands.withValue { $0.append(command) }
        return "registered"
      }
    }
    store.state.$host.withLock { $0 = Self.host }
    store.exhaustivity = .off

    await store.send(.pushTokenReceived(token: "abcd", deviceName: "iPhone"))
    await store.send(.refresh)
    await store.receive(\.snapshotResponse.success) {
      $0.connection = .connected
      $0.snapshot = Self.snapshot()
    }
    await store.receive(\.pushRegistered) {
      $0.registeredPushToken = "abcd"
    }
    #expect(commands.value.count == 1)
    #expect(commands.value[0].contains("'register-device' '--token' 'abcd'"))

    // A second poll doesn't register again.
    await store.send(.refresh)
    await store.receive(\.snapshotResponse.success)
    #expect(commands.value.count == 1)
  }

  @Test func snapshotFailureSurfacesTheMessage() async {
    let store = TestStore(initialState: RemoteAppFeature.State()) {
      RemoteAppFeature()
    } withDependencies: {
      $0.remoteClient.snapshot = { _ in throw RemoteConnectionError.authenticationRejected }
    }
    store.state.$host.withLock { $0 = Self.host }
    store.exhaustivity = .off

    await store.send(.refresh)
    await store.receive(\.snapshotResponse.failure) {
      $0.connection = .failed(RemoteConnectionError.authenticationRejected.localizedDescription)
    }
  }

  // MARK: Fork (remote hardening).

  @Test func failuresBackOffAndSuccessResets() async {
    let snapshots = LockIsolated(0)
    let fail = LockIsolated(true)
    let store = TestStore(initialState: RemoteAppFeature.State()) {
      RemoteAppFeature()
    } withDependencies: {
      $0.remoteClient.snapshot = { _ in
        snapshots.withValue { $0 += 1 }
        if fail.value { throw RemoteConnectionError.commandFailed(exitCode: 75, message: "") }
        return Self.snapshot()
      }
      $0.date = .constant(Date(timeIntervalSince1970: 1_000))
    }
    store.state.$host.withLock { $0 = Self.host }
    store.exhaustivity = .off

    // Failures 1, 2, 3 skip 0, 1, 3 ticks: retries 3, 6, 12 s apart.
    for (failures, skipped) in [(1, 0), (2, 1), (3, 3)] {
      await store.send(.refresh)
      await store.receive(\.snapshotResponse.failure) {
        $0.consecutiveSnapshotFailures = failures
        $0.pollTicksToSkip = skipped
        $0.lastFailure = .macAppNotAnswering
      }
      for _ in 0..<skipped { await store.send(.pollTick) }
      #expect(store.state.pollTicksToSkip == 0)
    }
    #expect(snapshots.value == 3)
    // A tick while backing off sends nothing; a tick at zero refreshes.
    fail.setValue(false)
    await store.send(.pollTick)
    await store.receive(\.refresh)
    await store.receive(\.snapshotResponse.success) {
      $0.consecutiveSnapshotFailures = 0
      $0.pollTicksToSkip = 0
      $0.lastFailure = nil
    }
    #expect(RemoteAppFeature.backoffTicks(afterFailures: 9) == 9)
  }

  /// #115: the first snapshot of a launch lost its channel right after connect.
  @Test func firstSnapshotChannelFailureRetriesOnceImmediately() async {
    let snapshots = LockIsolated(0)
    let store = TestStore(initialState: RemoteAppFeature.State()) {
      RemoteAppFeature()
    } withDependencies: {
      $0.remoteClient.snapshot = { _ in
        let attempt = snapshots.withValue {
          $0 += 1
          return $0
        }
        if attempt == 1 { throw RemoteConnection.channelAlreadyClosed }
        return Self.snapshot()
      }
    }
    store.state.$host.withLock { $0 = Self.host }
    store.exhaustivity = .off

    await store.send(.refresh)
    await store.receive(\.snapshotResponse.failure) {
      $0.consecutiveSnapshotFailures = 1
      $0.pollTicksToSkip = 0
      // Not shown as a failure: the retry is already on its way.
      $0.connection = .connecting
      $0.lastFailure = nil
    }
    await store.receive(\.refresh)
    await store.receive(\.snapshotResponse.success) {
      $0.connection = .connected
      $0.consecutiveSnapshotFailures = 0
      $0.pollTicksToSkip = 0
    }
    #expect(snapshots.value == 2)
  }

  @Test func repeatedChannelFailureBacksOff() async {
    let snapshots = LockIsolated(0)
    let store = TestStore(initialState: RemoteAppFeature.State()) {
      RemoteAppFeature()
    } withDependencies: {
      $0.remoteClient.snapshot = { _ in
        snapshots.withValue { $0 += 1 }
        throw RemoteConnection.channelAlreadyClosed
      }
    }
    store.state.$host.withLock { $0 = Self.host }
    store.exhaustivity = .off

    await store.send(.refresh)
    await store.receive(\.snapshotResponse.failure)
    await store.receive(\.refresh)
    await store.receive(\.snapshotResponse.failure) {
      $0.consecutiveSnapshotFailures = 2
      $0.pollTicksToSkip = 1
      $0.lastFailure = .channelFailed
      $0.connection = .failed(RemoteFailure.channelFailed.message)
    }
    // No third attempt until the poll comes round: one tick is skipped first.
    await store.send(.pollTick) {
      $0.pollTicksToSkip = 0
    }
    #expect(snapshots.value == 2)
  }

  @Test func pollTickNeverStacksOnAnInFlightSnapshot() async {
    var state = RemoteAppFeature.State()
    state.$host.withLock { $0 = Self.host }
    state.snapshotInFlight = true
    let store = TestStore(initialState: state) { RemoteAppFeature() }
    // Exhaustive: a `.refresh` here would fail the test.
    await store.send(.pollTick)
  }

  @Test func leavingTheAppMidSnapshotIsNotAFailure() async {
    let snapshots = LockIsolated(0)
    let disconnects = LockIsolated(0)
    let store = TestStore(initialState: RemoteAppFeature.State()) {
      RemoteAppFeature()
    } withDependencies: {
      $0.remoteClient.snapshot = { _ in
        let call = snapshots.withValue {
          $0 += 1
          return $0
        }
        // The first one is still out when the app leaves the foreground.
        if call == 1 { try await Task.never() }
        return Self.snapshot()
      }
      $0.remoteClient.disconnect = { disconnects.withValue { $0 += 1 } }
      $0.continuousClock = TestClock()
    }
    store.state.$host.withLock { $0 = Self.host }
    store.exhaustivity = .off

    await store.send(.refresh) { $0.snapshotInFlight = true }
    await store.send(.scenePhaseChanged(isActive: false)) {
      $0.isSceneActive = false
      $0.snapshotInFlight = false
    }
    .finish()
    #expect(disconnects.value == 1)
    #expect(store.state.consecutiveSnapshotFailures == 0)
    #expect(store.state.pollTicksToSkip == 0)
    #expect(store.state.lastFailure == nil)
    #expect(store.state.connection == .connecting)

    await store.send(.scenePhaseChanged(isActive: true)) { $0.isSceneActive = true }
    await store.receive(\.refresh) { $0.snapshotInFlight = true }
    await store.receive(\.snapshotResponse.success) {
      $0.snapshotInFlight = false
      $0.connection = .connected
    }
    #expect(snapshots.value == 2)

    await store.send(.scenePhaseChanged(isActive: false)).finish()
  }

  @Test func aSnapshotFailureWhileInactiveIsIgnored() async {
    var state = RemoteAppFeature.State()
    state.$host.withLock { $0 = Self.host }
    state.isSceneActive = false
    state.snapshotInFlight = true
    state.connection = .connected
    let store = TestStore(initialState: state) { RemoteAppFeature() }
    // Exhaustive: no count, no backoff, no `lastFailure`, no `connection` change.
    await store.send(.snapshotResponse(.failure(RemoteConnectionError.authenticationRejected))) {
      $0.snapshotInFlight = false
    }
  }

  @Test func becomingActiveWhileActiveDoesNothing() async {
    var state = RemoteAppFeature.State()
    state.$host.withLock { $0 = Self.host }
    state.diagnosticsShipped = true
    let store = TestStore(initialState: state) { RemoteAppFeature() }
    // Exhaustive: restarting the poll would send `.refresh`.
    await store.send(.scenePhaseChanged(isActive: true))
  }

  @Test func appNotAnsweringSaysSoAndShipsDiagnosticsOnce() async {
    let uploads = LockIsolated(0)
    let clock = LockIsolated(Date(timeIntervalSince1970: 1_000))
    let store = TestStore(initialState: RemoteAppFeature.State()) {
      RemoteAppFeature()
    } withDependencies: {
      $0.remoteClient.snapshot = { _ in throw RemoteConnectionError.commandFailed(exitCode: 75, message: "x") }
      $0.remoteClient.run = { _, _ in
        uploads.withValue { $0 += 1 }
        return ""
      }
      $0.diagnosticsShipper = DiagnosticsShipper(
        items: { [.init(name: "breadcrumbs.log", data: Data("a".utf8), localURL: nil)] }, delivered: { _ in })
      $0.date = DateGenerator { clock.value }
    }
    store.state.$host.withLock { $0 = Self.host }
    store.exhaustivity = .off

    await store.send(.refresh)
    await store.receive(\.snapshotResponse.failure) {
      $0.connection = .failed(RemoteFailure.macAppNotAnswering.message)
    }
    await store.receive(\.diagnosticsShipped)
    #expect(uploads.value == 1)

    // Inside the 10 minutes: no second ship.
    clock.withValue { $0.addTimeInterval(60) }
    await store.send(.refresh)
    await store.receive(\.snapshotResponse.failure)
    #expect(uploads.value == 1)

    // After it: one more.
    clock.withValue { $0.addTimeInterval(RemoteAppFeature.failureDiagnosticsInterval) }
    await store.send(.refresh)
    await store.receive(\.snapshotResponse.failure)
    await store.receive(\.diagnosticsShipped)
    #expect(uploads.value == 2)
  }

  @Test func unreachableMacShipsNothing() async {
    let uploads = LockIsolated(0)
    let store = TestStore(initialState: RemoteAppFeature.State()) {
      RemoteAppFeature()
    } withDependencies: {
      $0.remoteClient.snapshot = { _ in throw URLError(.notConnectedToInternet) }
      $0.remoteClient.run = { _, _ in
        uploads.withValue { $0 += 1 }
        return ""
      }
      $0.diagnosticsShipper = DiagnosticsShipper(
        items: { [.init(name: "breadcrumbs.log", data: Data("a".utf8), localURL: nil)] }, delivered: { _ in })
    }
    store.state.$host.withLock { $0 = Self.host }
    store.exhaustivity = .off
    await store.send(.refresh)
    await store.receive(\.snapshotResponse.failure) {
      $0.lastFailure = .networkUnreachable
    }
    #expect(uploads.value == 0)
  }

  @Test func aCachedSnapshotShowsTheMacAsBusy() async {
    let stale = {
      var snapshot = Self.snapshot()
      snapshot.staleSince = Date(timeIntervalSince1970: 0)
      return snapshot
    }()
    let snapshots = LockIsolated([stale, Self.snapshot()])
    let store = TestStore(initialState: RemoteAppFeature.State()) {
      RemoteAppFeature()
    } withDependencies: {
      $0.remoteClient.snapshot = { _ in snapshots.withValue { $0.removeFirst() } }
    }
    store.state.$host.withLock { $0 = Self.host }
    store.exhaustivity = .off
    await store.send(.refresh)
    await store.receive(\.snapshotResponse.success)
    #expect(store.state.busySince == Date(timeIntervalSince1970: 0))
    await store.send(.refresh)
    await store.receive(\.snapshotResponse.success)
    #expect(store.state.busySince == nil)
  }

  @Test func failureClassification() {
    #expect(RemoteFailure(RemoteConnectionError.commandFailed(exitCode: 75, message: "")) == .macAppNotAnswering)
    #expect(RemoteFailure(RemoteConnectionError.timedOut(seconds: 30)) == .macAppNotAnswering)
    #expect(
      RemoteFailure(RemoteConnectionError.commandFailed(exitCode: 1, message: "No such tab."))
        == .commandError("No such tab."))
    #expect(RemoteFailure(RemoteConnectionError.notConfigured) == .notConfigured)
    if case .sshRejected = RemoteFailure(RemoteConnectionError.authenticationRejected) {} else {
      Issue.record("auth rejection should classify as sshRejected")
    }
    #expect(RemoteFailure(URLError(.timedOut)) == .networkUnreachable)
    #expect(RemoteFailure(RemoteConnection.channelAlreadyClosed) == .channelFailed)
    #expect(RemoteFailure.macAppNotAnswering.reachedMac)
    #expect(!RemoteFailure.networkUnreachable.reachedMac)
  }

  @Test func newTabOpensTheTerminalOnceTheTabAppears() async {
    let snapshots = LockIsolated([Self.snapshot(tabs: [])])
    let store = TestStore(initialState: RemoteAppFeature.State()) {
      RemoteAppFeature()
    } withDependencies: {
      $0.uuid = .constant(UUID(uuidString: Self.tab.id)!)
      $0.remoteClient.run = { _, _ in Self.tab.id }
      $0.remoteClient.snapshot = { _ in snapshots.withValue { $0.removeFirst() } }
    }
    store.state.$host.withLock { $0 = Self.host }
    store.exhaustivity = .off

    await store.send(.newTabTapped(worktreeID: "%2Frepo%2Ffeature", input: "claude")) {
      $0.pendingOpen = .tab(worktreeID: "%2Frepo%2Ffeature", tabID: Self.tab.id)
      $0.pendingOpenAsChat = true
      $0.actionInFlight = true
    }
    snapshots.withValue { $0.append(Self.snapshot()) }
    await store.receive(\.commandFinished.success)
    // The first refresh races the Mac: no tab yet, so nothing opens.
    await store.receive(\.snapshotResponse.success)
    #expect(store.state.pager == nil)
    await store.send(.refresh)
    // A tab started with `claude` opens as chat, even before its agent badge shows.
    await store.receive(\.snapshotResponse.success) {
      $0.pendingOpen = nil
      $0.pendingOpenAsChat = false
      $0.selectedWorktreeID = "%2Frepo%2Ffeature"
      $0.pager = WorktreePagerFeature.State(
        worktreeID: "%2Frepo%2Ffeature", worktreeName: "feature", pages: [Self.tab], selection: Self.tab.surfaceID,
        forceChat: true)
    }
    // A Claude just started from the phone opens with the keyboard up.
    #expect(
      store.state.pager?.live
        == .chat(ClaudeChatFeature.State(surfaceID: Self.tab.surfaceID, tabTitle: "claude", focusComposerOnAppear: true)))
  }

  // MARK: Fork (quick worktree).

  @Test func quickWorktreeCreatesRandomlyStartsClaudeAndOpensTheChat() async {
    let commands = LockIsolated<[String]>([])
    let store = TestStore(initialState: RemoteAppFeature.State()) {
      RemoteAppFeature()
    } withDependencies: {
      $0.remoteClient.run = { command, _ in
        commands.withValue { $0.append(command) }
        return command.contains("worktree-new") ? "Creating…\n/repo/feature" : ""
      }
      $0.remoteClient.snapshot = { _ in Self.snapshot() }
      $0.continuousClock = TestClock()
    }
    store.state.$host.withLock { $0 = Self.host }
    store.exhaustivity = .off
    let repository = Self.snapshot().repositories[0]

    await store.send(.newWorktreeTapped(repository)) {
      $0.quickCreatingRepositoryID = "%2Frepo"
    }
    await store.receive(\.quickWorktreeCreated.success, "%2Frepo%2Ffeature") {
      $0.quickCreatingRepositoryID = nil
      $0.selectedWorktreeID = "%2Frepo%2Ffeature"
      $0.pendingOpen = .firstTab(worktreeID: "%2Frepo%2Ffeature")
      $0.pendingOpenAsChat = true
    }
    #expect(
      commands.value == [
        "'supacode' 'repo' 'worktree-new' '-r' '%2Frepo' '--random' '--fetch' '--background'",
        "'supacode' 'tab' 'send' '-w' '%2Frepo%2Ffeature' '-i' 'claude --permission-mode plan' '--background'",
      ])
    await store.receive(\.snapshotResponse.success) {
      $0.pendingOpen = nil
      $0.pendingOpenAsChat = false
      $0.pager = WorktreePagerFeature.State(
        worktreeID: "%2Frepo%2Ffeature", worktreeName: "feature", pages: [Self.tab], selection: Self.tab.surfaceID,
        forceChat: true)
    }
    #expect(store.state.destination == nil)
    #expect(
      store.state.pager?.live
        == .chat(ClaudeChatFeature.State(surfaceID: Self.tab.surfaceID, tabTitle: "claude", focusComposerOnAppear: true)))
  }

  @Test func quickWorktreeWithABlankStartCommandOnlyOpensTheShell() async {
    let commands = LockIsolated<[String]>([])
    let store = TestStore(initialState: RemoteAppFeature.State()) {
      RemoteAppFeature()
    } withDependencies: {
      $0.remoteClient.run = { command, _ in
        commands.withValue { $0.append(command) }
        return "/repo/feature"
      }
      $0.remoteClient.snapshot = { _ in Self.snapshot() }
      $0.continuousClock = TestClock()
    }
    store.state.$host.withLock { $0 = Self.host }
    store.state.$quickWorktreeStartCommand.withLock { $0 = "  " }
    store.exhaustivity = .off

    await store.send(.newWorktreeTapped(Self.snapshot().repositories[0]))
    await store.receive(\.quickWorktreeCreated.success) {
      $0.pendingOpenAsChat = false
    }
    #expect(commands.value.count == 1)
    await store.receive(\.snapshotResponse.success)
    #expect(store.state.pager?.live == nil)
  }

  @Test func quickWorktreeIgnoresTapsWhileOneIsBeingMade() async {
    var state = RemoteAppFeature.State()
    state.quickCreatingRepositoryID = "%2Fother"
    let store = TestStore(initialState: state) {
      RemoteAppFeature()
    } withDependencies: {
      $0.remoteClient.run = { _, _ in
        Issue.record("A second create must not run")
        return ""
      }
    }
    await store.send(.newWorktreeTapped(Self.snapshot().repositories[0]))
  }

  @Test func quickWorktreeFailureShowsTheMessage() async {
    let store = TestStore(initialState: RemoteAppFeature.State()) {
      RemoteAppFeature()
    } withDependencies: {
      $0.remoteClient.run = { _, _ in throw RemoteConnectionError.authenticationRejected }
      $0.remoteClient.snapshot = { _ in Self.snapshot() }
    }
    store.state.$host.withLock { $0 = Self.host }
    store.exhaustivity = .off

    await store.send(.newWorktreeTapped(Self.snapshot().repositories[0]))
    await store.receive(\.quickWorktreeCreated.failure) {
      $0.quickCreatingRepositoryID = nil
      $0.banner = RemoteConnectionError.authenticationRejected.localizedDescription
    }
    #expect(store.state.pendingOpen == nil)
  }

  @Test func quickWorktreeOffOpensTheSheet() async {
    let store = TestStore(initialState: RemoteAppFeature.State()) {
      RemoteAppFeature()
    }
    store.state.$quickWorktreeEnabled.withLock { $0 = false }
    store.exhaustivity = .off

    await store.send(.newWorktreeTapped(Self.snapshot().repositories[0]))
    await store.receive(\.newWorktreeOptionsTapped)
    #expect(store.state.destination == .newWorktree(NewWorktreeFeature.State(repositoryID: "%2Frepo", repositoryName: "repo")))
    #expect(store.state.quickCreatingRepositoryID == nil)
  }

  @Test func longPressOptionsOpenTheSheetWithQuickCreateOn() async {
    let store = TestStore(initialState: RemoteAppFeature.State()) {
      RemoteAppFeature()
    }
    store.exhaustivity = .off

    await store.send(.newWorktreeOptionsTapped(Self.snapshot().repositories[0])) {
      $0.destination = .newWorktree(NewWorktreeFeature.State(repositoryID: "%2Frepo", repositoryName: "repo"))
    }
  }

  @Test func pushTapOpensTheReportedSurface() async {
    var state = RemoteAppFeature.State()
    state.snapshot = Self.snapshot()
    let store = TestStore(initialState: state) {
      RemoteAppFeature()
    } withDependencies: {
      $0.remoteClient.snapshot = { _ in Self.snapshot() }
    }
    store.state.$host.withLock { $0 = Self.host }
    store.exhaustivity = .off

    let payload = RemotePushPayload(
      kind: .awaitingInput, worktreeID: "%2Frepo%2Ffeature", surfaceID: Self.tab.surfaceID.lowercased())
    await store.send(.pushTapped(payload)) {
      $0.selectedWorktreeID = "%2Frepo%2Ffeature"
      $0.pager = WorktreePagerFeature.State(
        worktreeID: "%2Frepo%2Ffeature", worktreeName: "feature", pages: [Self.tab], selection: Self.tab.surfaceID)
    }
    // The push's lowercase surface ID resolves to the tab's own spelling.
    #expect(store.state.pager?.selection == Self.tab.surfaceID)
  }

  @Test func archivedWorktreesAreHiddenUnlessRequested() {
    var state = RemoteAppFeature.State()
    state.snapshot = Self.snapshot(status: .archived)
    #expect(state.sidebarSections.map(\.rows.count) == [0])
    state.showArchived = true
    #expect(state.sidebarSections.first?.rows.map(\.title) == ["feature"])
  }

  @Test func unarchiveRunsTheCommandWithoutConfirming() async {
    let commands = LockIsolated<[String]>([])
    let store = TestStore(initialState: RemoteAppFeature.State()) {
      RemoteAppFeature()
    } withDependencies: {
      $0.remoteClient.run = { command, _ in
        commands.withValue { $0.append(command) }
        return ""
      }
      $0.remoteClient.snapshot = { _ in Self.snapshot(status: .unpinned) }
    }
    store.state.$host.withLock { $0 = Self.host }
    store.exhaustivity = .off
    let worktree = Self.snapshot(status: .archived).repositories[0].worktrees[0]

    await store.send(.unarchiveTapped(worktree)) {
      $0.actionInFlight = true
    }
    await store.receive(\.commandFinished.success)
    #expect(store.state.destination == nil)
    #expect(commands.value == ["'supacode' 'worktree' 'unarchive' '-w' '%2Frepo%2Ffeature' '--background'"])
  }

  // MARK: Active section.

  nonisolated static func worktree(
    _ name: String,
    status: RemoteWorktree.Status = .unpinned,
    agents: [RemoteAgent.Activity] = [],
    hasError: Bool = false,
    background: [String] = []
  ) -> RemoteWorktree {
    RemoteWorktree(
      id: "%2Frepo%2F\(name)", name: name, detail: "", status: status, isFocused: false, isMissing: false,
      agents: agents.map { RemoteAgent(agent: "claude", displayName: "Claude Code", activity: $0) },
      isWorking: agents.contains(.busy), hasError: hasError, backgroundCommands: background, tabs: []
    )
  }

  @Test func activeClassificationMirrorsTheMacSidebar() {
    #expect(Self.worktree("idle", agents: [.idle]).activityRank == 2)
    #expect(Self.worktree("bg", background: ["npm run dev"]).activityRank == 2)
    #expect(Self.worktree("busy", agents: [.busy, .idle]).activityRank == 1)
    #expect(Self.worktree("waiting", agents: [.busy, .awaitingInput]).activityRank == 0)
    #expect(Self.worktree("error", hasError: true).activityRank == 0)
    #expect(Self.worktree("plain").isActive == false)
    #expect(Self.worktree("old", status: .archived, agents: [.awaitingInput]).isActive == false)
  }

  @Test func activeWorktreesSortByUrgencyThenNameAndLeaveTheirRepo() {
    var state = RemoteAppFeature.State()
    state.snapshot = RemoteSnapshot(
      hostName: "Test Mac",
      generatedAt: Date(timeIntervalSince1970: 0),
      repositories: [
        RemoteRepository(
          id: "%2Fa", name: "a", path: "/a", remoteHost: nil, isGitRepository: true,
          worktrees: [
            Self.worktree("main", status: .main),
            Self.worktree("Zeta", agents: [.idle]),
            Self.worktree("beta", agents: [.busy]),
          ]
        ),
        RemoteRepository(
          id: "%2Fb", name: "b", path: "/b", remoteHost: nil, isGitRepository: true,
          worktrees: [
            Self.worktree("alpha", agents: [.idle]),
            Self.worktree("gamma", status: .pinned, agents: [.awaitingInput]),
          ]
        ),
      ]
    )
    // No `sidebar` (an older Mac): the companion's own Active rule.
    let sections = state.sidebarSections
    #expect(sections.first?.kind == .active)
    #expect(sections.first?.rows.map(\.title) == ["gamma", "beta", "alpha", "Zeta"])
    #expect(
      sections.first?.rows.map(\.subtitle)
        == ["b", "a", "b", "a"].map {
          .highlight(repo: $0, repoTint: nil, trail: nil, hostLabel: nil)
        })
    #expect(sections.dropFirst().map { $0.rows.map(\.title) } == [["main"], []])
  }

  // MARK: Mac sidebar presentation.

  nonisolated static func row(_ name: String, repo: String = "%2Fa") -> SidebarRowPresentation {
    SidebarRowPresentation(id: "\(repo)%2F\(name)", repositoryID: repo, title: name)
  }

  nonisolated static func presentationSnapshot(groupCollapsed: Bool = false) -> RemoteSnapshot {
    let rows = ["pin", "busy", "main", "plain", "other"].map { Self.row($0) }
    let sidebar = SidebarPresentation(
      sections: [
        .pinned(rowIDs: [rows[0].id]),
        .active(rowIDs: [rows[1].id]),
        .repositoryGroup(name: "Work", isCollapsed: groupCollapsed, repositoryIDs: ["%2Fa"]),
        .repository(
          .init(
            id: "%2Fa", title: "Alpha", tint: .blue, hostLabel: nil, isGitRepository: true,
            rowIDs: [rows[2].id, rows[3].id], hoistedPinnedCount: 1, hoistedActiveCount: 1
          )
        ),
        .repository(
          .init(id: "%2Fb", title: "b", tint: nil, hostLabel: nil, isGitRepository: true, rowIDs: [rows[4].id])
        ),
      ],
      rows: Dictionary(uniqueKeysWithValues: rows.map { ($0.id, $0) })
    )
    return RemoteSnapshot(
      hostName: "Test Mac",
      generatedAt: Date(timeIntervalSince1970: 0),
      repositories: [
        RemoteRepository(
          id: "%2Fa", name: "a", path: "/a", remoteHost: nil, isGitRepository: true,
          worktrees: [Self.worktree("old", status: .archived)]
        )
      ],
      sidebar: sidebar
    )
  }

  @Test func macSidebarDrivesSectionsInItsOrder() {
    var state = RemoteAppFeature.State()
    state.snapshot = Self.presentationSnapshot()
    let sections = state.sidebarSections
    #expect(sections.map(\.id) == ["pinned", "active", "group-Work", "repo-%2Fa", "repo-%2Fb"])
    #expect(sections.map { $0.rows.map(\.title) } == [["pin"], ["busy"], [], ["main", "plain"], ["other"]])
    if case .repository(let alpha) = sections[3].kind {
      #expect(alpha.hoistSummary == "+1 pinned, +1 active")
    } else {
      Issue.record("expected the Alpha repository section")
    }
  }

  @Test func collapsedGroupHidesItsRepositoriesUntilExpandedLocally() async {
    var initial = RemoteAppFeature.State()
    initial.snapshot = Self.presentationSnapshot(groupCollapsed: true)
    #expect(initial.sidebarSections.map(\.id) == ["pinned", "active", "group-Work", "repo-%2Fb"])
    let store = TestStore(initialState: initial) { RemoteAppFeature() }
    await store.send(.toggleGroup(name: "Work")) {
      $0.groupOverrides = ["Work": false]
    }
    #expect(store.state.sidebarSections.map(\.id) == ["pinned", "active", "group-Work", "repo-%2Fa", "repo-%2Fb"])
    await store.send(.toggleGroup(name: "Work")) {
      $0.groupOverrides = ["Work": true]
    }
  }

  @Test func archivedRowsJoinTheirRepositoryFromTheLegacyList() {
    var state = RemoteAppFeature.State()
    state.snapshot = Self.presentationSnapshot()
    state.showArchived = true
    let alpha = state.sidebarSections.first { $0.id == "repo-%2Fa" }
    #expect(alpha?.rows.map(\.title) == ["main", "plain", "old"])
    #expect(alpha?.rows.last?.subtitle == .plain("Archived"))
  }

  @Test func agentTabsSortFirstKeepingMacOrder() {
    func tab(_ id: String, _ activity: RemoteAgent.Activity?) -> RemoteTab {
      RemoteTab(
        id: id, title: id, kind: .terminal, isFocused: false, surfaceID: id,
        agents: activity.map { [RemoteAgent(agent: "claude", displayName: "Claude Code", activity: $0)] } ?? []
      )
    }
    let tabs = [tab("s1", nil), tab("idle", .idle), tab("s2", nil), tab("busy", .busy), tab("wait", .awaitingInput)]
    #expect(tabs.sortedByActivity.map(\.id) == ["wait", "busy", "idle", "s1", "s2"])
  }

  // MARK: Claude chat.

  nonisolated static func claudeResponse(offset: Int, lines: [ClaudeTranscriptLine], screen: [String] = []) -> String {
    let response = ClaudeSessionResponse(sessionID: "s1", status: "idle", offset: offset, lines: lines, screen: screen)
    return String(decoding: try! JSONEncoder().encode(response), as: UTF8.self)
  }

  nonisolated static func userLine(_ text: String) -> ClaudeTranscriptLine {
    ClaudeTranscriptLine(type: "user", uuid: UUID().uuidString, message: .init(role: "user", content: .text(text)))
  }

  @Test func claudeTabsOpenAsChatAndShellTabsAsTerminal() async {
    var state = RemoteAppFeature.State()
    state.snapshot = Self.snapshot(tabs: [Self.claudeTab, Self.tab])
    let store = TestStore(initialState: state) { RemoteAppFeature() }
    await store.send(.openTab(Self.claudeTab, worktreeID: Self.worktreeID)) {
      $0.pager = WorktreePagerFeature.State(
        worktreeID: Self.worktreeID, worktreeName: "feature", pages: [Self.claudeTab, Self.tab], selection: "S1")
    }
    #expect(store.state.pager?.live == .chat(ClaudeChatFeature.State(surfaceID: "S1", tabTitle: "Claude Code")))
    // Swiping to the shell drops the chat: only the page on screen is live.
    await store.send(.pager(.presented(.binding(.set(\.selection, Self.tab.surfaceID))))) {
      $0.pager?.selection = Self.tab.surfaceID
      $0.pager?.live = nil
    }
    #expect(store.state.pager?.selectedMode == .terminal)
    store.exhaustivity = .off
    await store.send(.pager(.dismiss)) { $0.pager = nil }
  }

  // MARK: Pager.

  nonisolated static let worktreeID = "%2Frepo%2Ffeature"

  nonisolated static let claudeTab = RemoteTab(
    id: "T1", title: "Claude Code", kind: .terminal, isFocused: false, surfaceID: "S1",
    agents: [RemoteAgent(agent: "claude", displayName: "Claude Code", activity: .busy)])

  nonisolated static let sideTab = RemoteTab(
    id: "T2", title: "side", kind: .terminal, isFocused: false, surfaceID: "S2", agents: [], view: .claudeSidebar)

  @Test func selectingAWorktreeWithOneClaudeTabOpensIt() async {
    var state = RemoteAppFeature.State()
    state.snapshot = Self.snapshot(tabs: [Self.tab, Self.claudeTab, Self.sideTab])
    let store = TestStore(initialState: state) { RemoteAppFeature() }
    await store.send(.selectWorktree(Self.worktreeID)) {
      $0.selectedWorktreeID = Self.worktreeID
      $0.pager = WorktreePagerFeature.State(
        worktreeID: Self.worktreeID, worktreeName: "feature", pages: [Self.tab, Self.claudeTab, Self.sideTab],
        selection: "S1")
    }
    // Pages keep the Mac's order, not activity order.
    #expect(store.state.pager?.pages.map(\.surfaceID) == [Self.tab.surfaceID, "S1", "S2"])
  }

  @Test func selectingAWorktreeWithTwoClaudeTabsShowsItsTabs() async {
    var second = Self.claudeTab
    second.id = "T9"
    second.surfaceID = "S9"
    var state = RemoteAppFeature.State()
    state.snapshot = Self.snapshot(tabs: [Self.claudeTab, second])
    let store = TestStore(initialState: state) { RemoteAppFeature() }
    await store.send(.selectWorktree(Self.worktreeID)) {
      $0.selectedWorktreeID = Self.worktreeID
    }
  }

  @Test func pushWhileThePagerIsOpenRetargetsIt() async {
    var state = RemoteAppFeature.State()
    state.snapshot = Self.snapshot(tabs: [Self.claudeTab, Self.tab])
    state.pager = WorktreePagerFeature.State(
      worktreeID: Self.worktreeID, worktreeName: "feature", pages: [Self.claudeTab, Self.tab], selection: "S1")
    let store = TestStore(initialState: state) {
      RemoteAppFeature()
    } withDependencies: {
      $0.remoteClient.snapshot = { _ in Self.snapshot(tabs: [Self.claudeTab, Self.tab]) }
    }
    store.state.$host.withLock { $0 = Self.host }
    store.exhaustivity = .off
    let payload = RemotePushPayload(kind: .finished, worktreeID: Self.worktreeID, surfaceID: Self.tab.surfaceID)
    await store.send(.pushTapped(payload)) {
      $0.selectedWorktreeID = Self.worktreeID
      $0.pager?.selection = Self.tab.surfaceID
      $0.pager?.live = nil
    }
  }

  @Test func pushForAClosedTabGivesUpAfterTwoSnapshots() async {
    let events = LockIsolated<[ActivityEvent]>([])
    var state = RemoteAppFeature.State()
    state.snapshot = Self.snapshot()
    let store = TestStore(initialState: state) {
      RemoteAppFeature()
    } withDependencies: {
      $0.remoteClient.snapshot = { _ in Self.snapshot() }
      $0.continuousClock = TestClock()
      $0.activityRecorder = ActivityRecorder { event in events.withValue { $0.append(event) } }
    }
    store.state.$host.withLock { $0 = Self.host }
    store.exhaustivity = .off
    let payload = RemotePushPayload(kind: .finished, worktreeID: Self.worktreeID, surfaceID: "GONE")
    await store.send(.pushTapped(payload)) {
      $0.pendingOpen = .surface(worktreeID: Self.worktreeID, surfaceID: "GONE", fromPush: true)
    }
    await store.receive(\.snapshotResponse.success) { $0.pendingOpenMisses = 1 }
    #expect(events.value.map(\.event) == ["push_tapped"])
    await store.send(.refresh)
    await store.receive(\.snapshotResponse.success) {
      $0.pendingOpen = nil
      $0.banner = RemoteAppFeature.tabClosedMessage
    }
    #expect(store.state.pager == nil)
    #expect(events.value.map(\.event) == ["push_tapped", "open_tab"])
    #expect(events.value.last?.outcome == .failed)
    #expect(events.value.last?.attributes == ["surface": "GONE"])
    #expect(store.state.selectedWorktreeID == Self.worktreeID)
  }

  @Test func pushWithTheMacUnreachableTimesOut() async {
    let clock = TestClock()
    let store = TestStore(initialState: RemoteAppFeature.State()) {
      RemoteAppFeature()
    } withDependencies: {
      $0.remoteClient.snapshot = { _ in throw RemoteConnectionError.authenticationRejected }
      $0.continuousClock = clock
    }
    store.state.$host.withLock { $0 = Self.host }
    store.exhaustivity = .off
    await store.send(.pushTapped(RemotePushPayload(kind: .finished, worktreeID: nil, surfaceID: "S1")))
    await clock.advance(by: RemoteAppFeature.pendingOpenTimeout)
    await store.receive(\.pendingOpenExpired) {
      $0.pendingOpen = nil
      $0.banner = RemoteAppFeature.tabClosedMessage
    }
  }

  @Test func commandTitledTabsGetAShortName() {
    let side = "node '/Users/me/Documents/claude-mods/sidebar/bin/sidebar-watch.mjs' '/Users/me/.claude/sidebar/s.json'"
    #expect(RemoteTab.displayTitle(title: side, view: nil) == "sidebar-watch")
    #expect(RemoteTab.displayTitle(title: side, view: .claudeSidebar) == "Side panel")
    #expect(RemoteTab.displayTitle(title: "/usr/local/bin/htop -d 5", view: nil) == "htop")
    #expect(RemoteTab.displayTitle(title: "python3 scripts/serve.py --port 8000", view: nil) == "serve")
    #expect(RemoteTab.displayTitle(title: "Claude Code", view: nil) == "Claude Code")
    #expect(RemoteTab.displayTitle(title: "  ", view: nil) == "Terminal")
    // Unknown view kinds aren't drawn natively, so they keep their own name.
    #expect(RemoteTab.displayTitle(title: "zsh", view: RemoteTabView(rawValue: "future")) == "zsh")
  }

  @Test func pagerKeepsAClosedTabUntilYouMoveOn() {
    var pager = WorktreePagerFeature.State(
      worktreeID: Self.worktreeID, worktreeName: "feature", pages: [Self.claudeTab, Self.tab], selection: "S1")
    pager.update(tabs: [Self.tab], worktreeName: "feature")
    #expect(pager.selectionClosed)
    #expect(pager.pages.map(\.surfaceID) == ["S1", Self.tab.surfaceID])
    #expect(pager.live == nil)
    pager.select(Self.tab.surfaceID)
    #expect(!pager.selectionClosed)
    #expect(pager.pages.map(\.surfaceID) == [Self.tab.surfaceID])
  }

  @Test func pagerPollsKeepAChatInPlace() {
    var pager = WorktreePagerFeature.State(
      worktreeID: Self.worktreeID, worktreeName: "feature", pages: [Self.claudeTab], selection: "S1")
    pager.live?.modify(\.chat) { $0.draft = "half-typed" }
    var renamed = Self.claudeTab
    renamed.title = "Claude Code (busy)"
    pager.update(tabs: [renamed, Self.sideTab], worktreeName: "feature")
    #expect(pager.live?.chat?.draft == "half-typed")
  }

  @Test func sidePanelTabsGoLiveAsThePanelAndChatCanSwitchToTerminal() async {
    let store = TestStore(
      initialState: WorktreePagerFeature.State(
        worktreeID: Self.worktreeID, worktreeName: "feature", pages: [Self.claudeTab, Self.sideTab],
        selection: "S2")
    ) { WorktreePagerFeature() }
    #expect(store.state.live == .sidePanel(SidePanelFeature.State(surfaceID: "S2", title: "side")))
    await store.send(.binding(.set(\.selection, "S1"))) {
      $0.selection = "S1"
      $0.live = .chat(ClaudeChatFeature.State(surfaceID: "S1", tabTitle: "Claude Code"))
    }
    await store.send(.showTerminalTapped) {
      $0.modeOverrides["S1"] = .terminal
      $0.live = nil
    }
    await store.send(.showChatTapped) {
      $0.modeOverrides["S1"] = .chat
      $0.live = .chat(ClaudeChatFeature.State(surfaceID: "S1", tabTitle: "Claude Code"))
    }
  }

  // SidePanelFeature's own tests live in SupacodeFeaturesTests (run on macOS and iOS).

  @Test func chatPollsFromTheLastOffsetAndRetiresTheOptimisticPrompt() async {
    let commands = LockIsolated<[String]>([])
    let responses = LockIsolated([
      Self.claudeResponse(offset: 10, lines: [Self.userLine("first")]),
      "",  // the input command's stdout
      Self.claudeResponse(offset: 20, lines: [Self.userLine("hello")]),
    ])
    let store = TestStore(initialState: ClaudeChatFeature.State(surfaceID: "S1", tabTitle: "claude")) {
      ClaudeChatFeature()
    } withDependencies: {
      $0.remoteClient.run = { command, _ in
        commands.withValue { $0.append(command) }
        return responses.withValue { $0.removeFirst() }
      }
    }
    store.state.$host.withLock { $0 = Self.host }
    store.exhaustivity = .off

    await store.send(.poll)
    await store.receive(\.response.success) {
      $0.offset = 10
      $0.hasLoaded = true
    }
    #expect(commands.value.last?.contains("'--since'") == false)

    await store.send(.binding(.set(\.draft, "hello")))
    await store.send(.sendTapped) {
      $0.draft = ""
      $0.pendingPrompt = "hello"
    }
    await store.receive(\.inputFinished)
    await store.receive(\.response.success) {
      $0.offset = 20
      $0.pendingPrompt = nil
    }
    #expect(commands.value[1].contains("'remote' 'input' '--surface' 'S1' '--text' 'hello' '--timeout' '10'"))
    #expect(commands.value[2].contains("'--since' '10' '--timeout' '10'"))
  }

  @Test func chatStreamsFramesAndDoesNotPollMeanwhile() async {
    let (lines, continuation) = AsyncThrowingStream<String, any Error>.makeStream()
    let commands = LockIsolated<[String]>([])
    let store = TestStore(initialState: ClaudeChatFeature.State(surfaceID: "S1", tabTitle: "claude")) {
      ClaudeChatFeature()
    } withDependencies: {
      $0.continuousClock = TestClock()
      $0.remoteClient.stream = { command, _ in
        commands.withValue { $0.append(command) }
        return lines
      }
      $0.remoteClient.run = { command, _ in
        commands.withValue { $0.append(command) }
        return ""
      }
    }
    store.state.$host.withLock { $0 = Self.host }
    store.exhaustivity = .off

    let task = await store.send(.task) { $0.isStreaming = true }
    continuation.yield(Self.claudeResponse(offset: 10, lines: [Self.userLine("first")]))
    await store.receive(\.response.success) {
      $0.offset = 10
      $0.hasLoaded = true
    }
    continuation.yield("")  // heartbeat
    continuation.yield(Self.claudeResponse(offset: 20, lines: [Self.userLine("hello")]))
    await store.receive(\.response.success) { $0.offset = 20 }
    #expect(store.state.transcript.lastUserText == "hello")

    await store.send(.poll)
    #expect(commands.value.count == 1)
    #expect(commands.value.first?.hasSuffix("'remote' 'claude' '--surface' 'S1' '--timeout' '10' '--follow'") == true)
    await task.cancel()
  }

  @Test func chatFallsBackToPollingWhenTheMacCannotStream() async {
    let clock = TestClock()
    let commands = LockIsolated<[String]>([])
    let streamAttempts = LockIsolated(0)
    let store = TestStore(initialState: ClaudeChatFeature.State(surfaceID: "S1", tabTitle: "claude")) {
      ClaudeChatFeature()
    } withDependencies: {
      $0.continuousClock = clock
      $0.remoteClient.stream = { _, _ in
        streamAttempts.withValue { $0 += 1 }
        return AsyncThrowingStream {
          $0.finish(throwing: RemoteConnectionError.commandFailed(exitCode: 64, message: "Unknown option '--follow'"))
        }
      }
      $0.remoteClient.run = { command, _ in
        commands.withValue { $0.append(command) }
        return Self.claudeResponse(offset: 10, lines: [])
      }
    }
    store.state.$host.withLock { $0 = Self.host }
    store.exhaustivity = .off

    await store.send(.task) { $0.isStreaming = true }
    await store.receive(\.streamEnded) { $0.isStreaming = false }
    await store.receive(\.response.success) { $0.offset = 10 }
    #expect(store.state.error == nil)
    await clock.advance(by: ClaudeChatFeature.pollInterval)
    await store.receive(\.response.success)
    #expect(commands.value.count == 2)
    #expect(commands.value.allSatisfy { !$0.contains("--follow") })
    #expect(commands.value.last?.contains("'--since' '10' '--timeout' '10'") == true)

    // Streaming is tried again after a spell of polling.
    #expect(streamAttempts.value == 1)
    await clock.advance(by: ClaudeChatFeature.pollInterval * ClaudeChatFeature.pollsBeforeStreamRetry)
    await store.receive(\.task)
    await store.receive(\.streamEnded)
    #expect(streamAttempts.value == 2)
    await store.skipInFlightEffects()
  }

  @Test func chatResumesARecycledStreamFromItsOffset() async {
    let commands = LockIsolated<[String]>([])
    let (open, openContinuation) = AsyncThrowingStream<String, any Error>.makeStream()
    let store = TestStore(initialState: ClaudeChatFeature.State(surfaceID: "S1", tabTitle: "claude")) {
      ClaudeChatFeature()
    } withDependencies: {
      $0.continuousClock = TestClock()
      $0.remoteClient.stream = { command, _ in
        let attempt = commands.withValue {
          $0.append(command)
          return $0.count
        }
        guard attempt == 1 else { return open }
        return AsyncThrowingStream {
          $0.yield(Self.claudeResponse(offset: 10, lines: [Self.userLine("first")]))
          $0.finish()
        }
      }
    }
    store.state.$host.withLock { $0 = Self.host }
    store.exhaustivity = .off

    await store.send(.task)
    await store.receive(\.response.success) { $0.offset = 10 }
    await store.receive(\.streamEnded)
    openContinuation.yield(Self.claudeResponse(offset: 20, lines: [Self.userLine("second")]))
    await store.receive(\.response.success) { $0.offset = 20 }
    #expect(store.state.isStreaming)
    #expect(commands.value.count == 2)
    #expect(commands.value.last?.hasSuffix("'--since' '10' '--timeout' '10' '--follow'") == true)
    await store.skipInFlightEffects()
  }

  @Test func chatPollsWhenTheStreamGoesSilent() async {
    let clock = TestClock()
    let (lines, continuation) = AsyncThrowingStream<String, any Error>.makeStream()
    let polls = LockIsolated(0)
    let store = TestStore(initialState: ClaudeChatFeature.State(surfaceID: "S1", tabTitle: "claude")) {
      ClaudeChatFeature()
    } withDependencies: {
      $0.continuousClock = clock
      $0.remoteClient.stream = { _, _ in lines }
      $0.remoteClient.run = { _, _ in
        polls.withValue { $0 += 1 }
        return Self.claudeResponse(offset: 10, lines: [])
      }
    }
    store.state.$host.withLock { $0 = Self.host }
    store.exhaustivity = .off

    await store.send(.task)
    // A heartbeat inside the window keeps the stream.
    await clock.advance(by: ClaudeChatFeature.streamTimeout - .seconds(1))
    continuation.yield("")
    await clock.advance(by: .seconds(1))
    #expect(store.state.isStreaming)
    #expect(polls.value == 0)

    await clock.advance(by: ClaudeChatFeature.streamTimeout)
    await store.receive(\.streamEnded) { $0.isStreaming = false }
    await store.receive(\.response.success) { $0.offset = 10 }
    #expect(polls.value == 1)
    await store.skipInFlightEffects()
  }

  @Test func choiceTapSendsItsDigit() async {
    let commands = LockIsolated<[String]>([])
    var state = ClaudeChatFeature.State(surfaceID: "S1", tabTitle: "claude")
    state.screen = ClaudeScreen(
      prompt: "Which?", choices: [.init(number: 1, label: "Red"), .init(number: 2, label: "Blue")])
    let store = TestStore(initialState: state) {
      ClaudeChatFeature()
    } withDependencies: {
      $0.remoteClient.run = { command, _ in
        commands.withValue { $0.append(command) }
        return command.contains("'claude'") ? Self.claudeResponse(offset: 1, lines: []) : ""
      }
    }
    store.state.$host.withLock { $0 = Self.host }
    store.exhaustivity = .off
    await store.send(.choiceTapped(2)) {
      $0.screen.choices = []
      $0.screen.prompt = nil
    }
    await store.receive(\.keyTapped)
    await store.receive(\.inputFinished)
    #expect(commands.value.first?.hasSuffix("'--key' '2' '--timeout' '10'") == true)
  }

  @Test func multiSelectTapsToggleInPlaceAndSubmitPressesRight() async {
    let commands = LockIsolated<[String]>([])
    var state = ClaudeChatFeature.State(surfaceID: "S1", tabTitle: "claude")
    state.screen = ClaudeScreen(
      prompt: "Which fruits?",
      choices: [
        .init(number: 1, label: "Apple", isChecked: false), .init(number: 2, label: "Cherry", isChecked: false),
      ])
    let store = TestStore(initialState: state) {
      ClaudeChatFeature()
    } withDependencies: {
      $0.remoteClient.run = { command, _ in
        commands.withValue { $0.append(command) }
        return ""
      }
    }
    store.state.$host.withLock { $0 = Self.host }
    store.exhaustivity = .off
    // The card stays up with the box ticked; no blink.
    await store.send(.choiceTapped(2)) { $0.screen.choices[1].isChecked = true }
    await store.receive(\.keyTapped)
    #expect(store.state.screen.prompt == "Which fruits?")
    // Submit keeps the card (disabled) until the review page arrives.
    await store.send(.multiSelectSubmitTapped) { $0.isSubmittingMultiSelect = true }
    await store.receive(\.keyTapped)
    await store.skipReceivedActions()
    #expect(store.state.screen.choices.count == 2)
    #expect(commands.value.first?.hasSuffix("'--key' '2' '--timeout' '10'") == true)
    #expect(commands.value.contains { $0.hasSuffix("'--key' 'right' '--timeout' '10'") })
  }

  /// Screen reads that predate a tap don't flip the box back.
  @Test func staleScreenReadsDontUndoATickOrBringBackTheQuestion() async {
    func response(_ screen: [String]) -> ClaudeSessionResponse {
      ClaudeSessionResponse(sessionID: "s1", status: "idle", offset: 1, lines: [], screen: screen, plan: nil)
    }
    func question(cherry: Bool) -> [String] {
      [
        "Which fruits?",
        "❯ 1. [ ] Apple",
        "  2. [\(cherry ? "✔" : " ")] Cherry",
        "Enter to select · ↑/↓ to navigate · Esc to cancel",
      ]
    }
    let review = ["Review your answers", "", "❯ 1. Submit answers", "  2. Cancel"]
    var state = ClaudeChatFeature.State(surfaceID: "S1", tabTitle: "claude")
    state.hasLoaded = true
    state.sessionID = "s1"
    state.screen = ClaudeScreen(lines: question(cherry: false))
    let store = TestStore(initialState: state) {
      ClaudeChatFeature()
    } withDependencies: {
      $0.remoteClient.run = { _, _ in "" }
    }
    store.state.$host.withLock { $0 = Self.host }
    store.exhaustivity = .off
    await store.send(.choiceTapped(2))
    await store.skipReceivedActions()
    await store.send(.response(.success(response(question(cherry: false)))))
    #expect(store.state.screen.choices[1].isChecked == true)
    await store.send(.response(.success(response(question(cherry: true)))))
    #expect(store.state.pendingToggles.isEmpty)
    await store.send(.multiSelectSubmitTapped)
    await store.skipReceivedActions()
    await store.send(.response(.success(response(question(cherry: true)))))
    #expect(store.state.isSubmittingMultiSelect)
    await store.send(.response(.success(response(review))))
    #expect(!store.state.isSubmittingMultiSelect)
    #expect(store.state.screen.prompt == "Review your answers")
  }

  @Test func planPromptCarriesThePlanAndAFreeTextChoiceTakesTheComposer() async {
    let planScreen = [
      " Claude has written up a plan and is ready to execute. Would you like to proceed?",
      "",
      " ❯ 1. Yes, and use auto mode",
      "   2. Yes, manually approve edits",
      "   3. Tell Claude what to change",
      "      shift+tab to approve with this feedback",
      " ctrl+g to edit in Nvim · ~/.claude/plans/p.md",
    ]
    let commands = LockIsolated<[String]>([])
    let responses = LockIsolated([
      String(
        decoding: try! JSONEncoder().encode(
          ClaudeSessionResponse(
            sessionID: "s1", status: "idle", offset: 1, lines: [], screen: planScreen, plan: "# Plan\n- step")),
        as: UTF8.self),
      "",  // key 3
      Self.claudeResponse(offset: 2, lines: [], screen: planScreen),
      "",  // feedback text
      Self.claudeResponse(offset: 3, lines: [], screen: ["  ⏸ manual mode on · ? for shortcuts"]),
    ])
    let store = TestStore(initialState: ClaudeChatFeature.State(surfaceID: "S1", tabTitle: "claude")) {
      ClaudeChatFeature()
    } withDependencies: {
      $0.remoteClient.run = { command, _ in
        commands.withValue { $0.append(command) }
        return responses.withValue { $0.removeFirst() }
      }
    }
    store.state.$host.withLock { $0 = Self.host }
    store.exhaustivity = .off

    await store.send(.poll)
    await store.receive(\.response.success)
    #expect(store.state.screen.isPlanApproval)
    #expect(store.state.plan == "# Plan\n- step")
    #expect(!store.state.canSend)

    await store.send(.choiceTapped(3)) { $0.freeTextChoice = 3 }
    await store.receive(\.keyTapped)
    await store.receive(\.inputFinished)
    await store.receive(\.response.success)
    #expect(store.state.plan == "# Plan\n- step")  // kept while the prompt is up

    await store.send(.binding(.set(\.draft, "split step 2")))
    #expect(store.state.canSend)
    await store.send(.sendTapped) {
      $0.draft = ""
      $0.freeTextChoice = nil
    }
    #expect(store.state.pendingPrompt == nil)
    await store.receive(\.inputFinished)
    await store.receive(\.response.success)
    #expect(store.state.plan == nil)
    #expect(commands.value[1].hasSuffix("'--key' '3' '--timeout' '10'"))
    #expect(commands.value[3].contains("'--text' 'split step 2' '--timeout' '10'"))
  }

  @Test func aChoiceTappedWhileTypingInTheFreeTextFieldLeavesTheFieldFirst() async {
    // Claude Code after "4. Type something else" was picked: the row is a text
    // field and the footer says "enter to submit". A bare digit would be typed
    // into the answer ("4. 2"), so the phone sends ↑ first.
    let typing = ClaudeScreen(lines: [
      "  Ask  Color   Size   Submit",
      "  Which color should the QA fixture use?",
      "    1. Red",
      "    2. Green",
      "    3. Blue",
      "  ❯ 4. Type something else",
      "",
      "  ↑/↓ to navigate · enter to submit · ctrl+g to edit in Nvim · esc to cancel",
    ])
    #expect(typing.isTypingFreeText)
    #expect(typing.choices.map(\.number) == [1, 2, 3, 4])
    let commands = LockIsolated<[String]>([])
    var state = ClaudeChatFeature.State(surfaceID: "S1", tabTitle: "claude")
    state.screen = typing
    state.freeTextChoice = 4
    let store = TestStore(initialState: state) {
      ClaudeChatFeature()
    } withDependencies: {
      $0.remoteClient.run = { command, _ in
        commands.withValue { $0.append(command) }
        return ""
      }
    }
    store.state.$host.withLock { $0 = Self.host }
    store.exhaustivity = .off

    // Tapping the field's own choice again types nothing.
    await store.send(.choiceTapped(4))
    #expect(commands.value.isEmpty)

    await store.send(.choiceTapped(2)) { $0.freeTextChoice = nil }
    await store.receive(\.keysTapped)
    await store.receive(\.inputFinished)
    // One key command (↑ then 2); a screen re-read may follow it.
    let keys = commands.value.filter { $0.contains("'input'") }
    #expect(keys.count == 1)
    #expect(keys.first?.contains("'--key' 'up' '--timeout' '10' && sleep 0.2 && ") == true)
    #expect(keys.first?.hasSuffix("'--key' '2' '--timeout' '10'") == true)

    let choosing = ClaudeScreen(lines: [
      "  ❯ 1. Red",
      "    2. Green",
      "    3. Type something else",
      "  ↑/↓ to navigate · ←/→ to switch · enter to select · esc to cancel",
    ])
    #expect(!choosing.isTypingFreeText)
  }

  @Test func modeSwitchWaitsOutAnUnreadableFooterThenPressesUntilTheTarget() async {
    let presses = LockIsolated(0)
    let screens = LockIsolated<[[String]]>([
      ["⏺ Printing a notice"],  // no footer: re-read, don't press
      ["  ⏵⏵ bypass permissions on (shift+tab to cycle)"],
      ["  ⏵⏵ auto mode on (shift+tab to cycle)"],
      ["  ⏸ plan mode on (shift+tab to cycle)"],
    ])
    var state = ClaudeChatFeature.State(surfaceID: "S1", tabTitle: "claude")
    state.screen = ClaudeScreen(lines: ["  ⏵⏵ bypass permissions on (shift+tab to cycle)"])
    let store = TestStore(initialState: state) {
      ClaudeChatFeature()
    } withDependencies: {
      $0.continuousClock = ImmediateClock()
      $0.remoteClient.run = { command, _ in
        if command.contains("'shift-tab'") {
          presses.withValue { $0 += 1 }
          return ""
        }
        let screen = screens.withValue { $0.count > 1 ? $0.removeFirst() : $0[0] }
        return Self.claudeResponse(offset: 1, lines: [], screen: screen)
      }
    }
    store.state.$host.withLock { $0 = Self.host }
    store.exhaustivity = .off
    await store.send(.modeSelected(.plan)) { $0.isSwitchingMode = true }
    await store.receive(\.modeSwitchFinished) {
      $0.isSwitchingMode = false
      $0.error = nil
    }
    #expect(presses.value == 2)
  }

  @Test func aVanishedSessionClearsLiveStateButKeepsTheTranscript() async {
    var state = ClaudeChatFeature.State(surfaceID: "S1", tabTitle: "claude")
    state.hasLoaded = true
    state.sessionID = "s1"
    state.status = "busy"
    state.transcript.append([Self.userLine("hi")])
    state.screen = ClaudeScreen(lines: ["✻ Working… (esc to interrupt)", "  ⏵⏵ auto mode on (shift+tab to cycle)"])
    let store = TestStore(initialState: state) {
      ClaudeChatFeature()
    } withDependencies: {
      $0.remoteClient.run = { _, _ in "{}" }
    }
    store.state.$host.withLock { $0 = Self.host }
    await store.send(.poll)
    await store.receive(\.response.success) {
      $0.sessionID = nil
      $0.status = nil
      $0.screen = ClaudeScreen()
    }
    #expect(store.state.isSessionMissing)
    #expect(!store.state.isBusy)
    #expect(store.state.transcript.items.count == 1)
  }

  @Test func nothingTypesIntoAnOpenQuestion() async {
    let commands = LockIsolated<[String]>([])
    var state = ClaudeChatFeature.State(surfaceID: "S1", tabTitle: "claude")
    state.screen = ClaudeScreen(lines: [
      "Which color?", "❯ 1. Red", "  2. Blue", "Enter to select · ↑/↓ to navigate · Esc to cancel",
    ])
    state.draft = "hello"
    let store = TestStore(initialState: state) {
      ClaudeChatFeature()
    } withDependencies: {
      $0.remoteClient.run = { command, _ in
        commands.withValue { $0.append(command) }
        return ""
      }
    }
    store.state.$host.withLock { $0 = Self.host }
    #expect(store.state.isAsking)
    #expect(!store.state.canSend)
    await store.send(.slashCommand("/model opus"))
    await store.send(.sendTapped)
    await store.send(.modeSelected(.plan))
    #expect(commands.value.isEmpty)
  }

  @Test func newWorktreeReportsTheEncodedID() async {
    let store = TestStore(
      initialState: NewWorktreeFeature.State(repositoryID: "%2Frepo", repositoryName: "repo")
    ) {
      NewWorktreeFeature()
    } withDependencies: {
      $0.remoteClient.run = { _, _ in "/repo/.worktrees/my branch" }
    }
    store.exhaustivity = .off
    await store.send(.submitTapped)
    await store.receive(\.delegate.created, "%2Frepo%2F.worktrees%2Fmy%20branch")
  }

  // MARK: Terminal attach filter.

  @Test func markerFilterHidesTheShellUntilTheMarker() {
    var filter = MarkerFilter(marker: Array("<M>".utf8))
    // The echoed command line spells the marker with escapes, never raw.
    let shell = filter.pass(Array("Last login: …\r\n$ stty -echo; printf '\\033'\r\n".utf8))
    // A marker split across chunks still matches.
    let half = filter.pass(Array("<M".utf8))
    let rest = filter.pass(Array(">screen".utf8))
    let after = filter.pass(Array("more".utf8))
    #expect(shell.isEmpty)
    #expect(half.isEmpty)
    #expect(rest == Array("screen".utf8))
    #expect(after == Array("more".utf8))
  }

  @Test func markerFilterGivesUpAfterTheLimit() {
    var filter = MarkerFilter(marker: Array("<M>".utf8))
    filter.limit = 4
    let first = filter.pass(Array("abc".utf8))
    let second = filter.pass(Array("de".utf8))
    #expect(first.isEmpty)
    #expect(second == Array("abcde".utf8))
  }

  @Test func attachLineNeverContainsTheRawMarker() {
    let line = TerminalSession.attachLine(Self.host, surfaceID: "S")
    #expect(MarkerFilter.firstRange(of: TerminalSession.marker, in: Array(line.utf8)) == nil)
    #expect(line.hasSuffix("'remote' 'attach' '--surface' 'S'\n"))
  }

  // MARK: Fork (remote widget).

  @Test func snapshotsAreSavedForTheWidget() async {
    let saved = LockIsolated<[WidgetSummary]>([])
    let store = TestStore(initialState: RemoteAppFeature.State()) {
      RemoteAppFeature()
    } withDependencies: {
      $0.widgetClient.save = { summary in saved.withValue { $0.append(summary) } }
    }
    store.exhaustivity = .off
    await store.send(.snapshotResponse(.success(Self.snapshot())))
    await store.finish()
    #expect(saved.value == [WidgetSummary(snapshot: Self.snapshot())])
  }

  @Test func widgetRowOpensItsTabLikeAPush() async {
    var state = RemoteAppFeature.State()
    state.snapshot = Self.snapshot()
    let store = TestStore(initialState: state) { RemoteAppFeature() }
    store.exhaustivity = .off
    let link = RemoteDeepLink.open(worktreeID: "%2Frepo%2Ffeature", surfaceID: Self.tab.surfaceID)
    await store.send(.linkOpened(link.url))
    await store.receive(\.pushTapped)
    #expect(store.state.selectedWorktreeID == "%2Frepo%2Ffeature")
    #expect(store.state.pager?.selection == Self.tab.surfaceID)
    await store.skipInFlightEffects()
  }

  @Test func idleWidgetRowOpensTheWorktree() async {
    var state = RemoteAppFeature.State()
    state.snapshot = Self.snapshot(tabs: [])
    let store = TestStore(initialState: state) { RemoteAppFeature() }
    store.exhaustivity = .off
    await store.send(.linkOpened(RemoteDeepLink.open(worktreeID: "%2Frepo%2Ffeature", surfaceID: nil).url))
    await store.receive(\.selectWorktree)
    #expect(store.state.selectedWorktreeID == "%2Frepo%2Ffeature")
    #expect(store.state.pager == nil)
    await store.send(.linkOpened(RemoteDeepLink.list.url))
    #expect(store.state.selectedWorktreeID == nil)
    await store.finish()
  }

  @Test func shareLinkStillChecksTheInbox() async throws {
    let checks = LockIsolated(0)
    let store = TestStore(initialState: RemoteAppFeature.State()) {
      RemoteAppFeature()
    } withDependencies: {
      $0.shareInboxClient.pending = {
        checks.withValue { $0 += 1 }
        return []
      }
    }
    await store.send(.linkOpened(try #require(URL(string: "supacode-remote://share"))))
    await store.finish()
    #expect(checks.value == 1)
  }

  // MARK: Leaving the foreground (#150).

  @Test func leavingTheForegroundPausesTheLiveChatBeforeDisconnectingAndReturningResumesIt() async {
    let events = LockIsolated<[String]>([])
    var state = RemoteAppFeature.State()
    state.pager = WorktreePagerFeature.State(
      worktreeID: "%2Frepo%2Ffeature", worktreeName: "feature", pages: [Self.tab], selection: Self.tab.surfaceID,
      forceChat: true)
    let store = TestStore(initialState: state) {
      RemoteAppFeature()
    } withDependencies: {
      $0.continuousClock = TestClock()
      $0.remoteClient.setDialsSuspended = { suspended in
        events.withValue { $0.append("suspended \(suspended)") }
      }
      $0.remoteClient.disconnect = { events.withValue { $0.append("disconnect") } }
      $0.remoteClient.stream = { _, _ in
        events.withValue { $0.append("stream") }
        return AsyncThrowingStream { _ in }
      }
    }
    store.exhaustivity = .off(showSkippedAssertions: false)

    await store.send(.scenePhaseChanged(isActive: false))
    await store.receive(\.pager.presented.live.presented.chat.pause)
    #expect(store.state.pager?.live?.chat?.isPaused == true)
    await store.receive(\.pager.presented.live.presented.chat.sidePanel.pause)
    #expect(store.state.pager?.live?.chat?.sidePanel.isPaused == true)
    await store.finish()
    #expect(events.value == ["suspended true", "disconnect"])

    await store.send(.scenePhaseChanged(isActive: true))
    await store.receive(\.pager.presented.live.presented.chat.resume)
    #expect(store.state.pager?.live?.chat?.isPaused == false)
    #expect(store.state.pager?.live?.chat?.isStreaming == true)
    await store.receive(\.pager.presented.live.presented.chat.sidePanel.resume)
    #expect(Array(events.value.prefix(3)) == ["suspended true", "disconnect", "suspended false"])
    await store.send(.pager(.dismiss))
  }

  @Test func leavingTheForegroundPausesTheLivePanelPage() async {
    var view = Self.tab
    view.view = .claudeSidebar
    var state = RemoteAppFeature.State()
    state.pager = WorktreePagerFeature.State(
      worktreeID: "%2Frepo%2Ffeature", worktreeName: "feature", pages: [view], selection: view.surfaceID)
    let store = TestStore(initialState: state) {
      RemoteAppFeature()
    } withDependencies: {
      $0.continuousClock = TestClock()
    }
    store.exhaustivity = .off(showSkippedAssertions: false)

    await store.send(.scenePhaseChanged(isActive: false))
    await store.receive(\.pager.presented.live.presented.sidePanel.pause)
    #expect(store.state.pager?.live?.sidePanel?.isPaused == true)
    await store.send(.scenePhaseChanged(isActive: true))
    await store.receive(\.pager.presented.live.presented.sidePanel.resume)
    #expect(store.state.pager?.live?.sidePanel?.isPaused == false)
  }
}
