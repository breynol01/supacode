import ComposableArchitecture
import Foundation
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

  nonisolated static func snapshot(tabs: [RemoteTab] = [tab], status: RemoteWorktree.Status = .pinned) -> RemoteSnapshot {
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
      $0.actionInFlight = true
    }
    snapshots.withValue { $0.append(Self.snapshot()) }
    await store.receive(\.commandFinished.success)
    // The first refresh races the Mac: no tab yet, so nothing opens.
    await store.receive(\.snapshotResponse.success)
    #expect(store.state.terminal == nil)
    await store.send(.refresh)
    await store.receive(\.snapshotResponse.success) {
      $0.pendingOpen = nil
      $0.selectedWorktreeID = "%2Frepo%2Ffeature"
      $0.terminal = .init(surfaceID: Self.tab.surfaceID, title: "claude")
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
      $0.terminal = .init(surfaceID: Self.tab.surfaceID, title: "claude")
    }
  }

  @Test func archivedWorktreesAreHiddenUnlessRequested() {
    var state = RemoteAppFeature.State()
    state.snapshot = Self.snapshot(status: .archived)
    #expect(state.visibleRepositories.first?.worktrees.isEmpty == true)
    state.showArchived = true
    #expect(state.visibleRepositories.first?.worktrees.count == 1)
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
}
