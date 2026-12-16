import ComposableArchitecture
import Foundation
import SupacodeRemoteKit
import Testing

@testable import SupacodeRemote

/// Fork (activity log): what the phone records, and that prompts stay out.
@MainActor
struct ActivityEventTests {
  private static func recorder(into events: LockIsolated<[ActivityEvent]>) -> ActivityRecorder {
    ActivityRecorder { event in events.withValue { $0.append(event) } }
  }

  @Test func quickWorktreeRecordsItsOutcomeAndDuration() async {
    let events = LockIsolated<[ActivityEvent]>([])
    let store = TestStore(initialState: RemoteAppFeature.State()) {
      RemoteAppFeature()
    } withDependencies: {
      $0.remoteClient.run = { _, _ in throw RemoteConnectionError.authenticationRejected }
      $0.remoteClient.snapshot = { _ in RemoteAppFeatureTests.snapshot() }
      $0.activityRecorder = Self.recorder(into: events)
    }
    store.state.$host.withLock { $0 = RemoteAppFeatureTests.host }
    store.exhaustivity = .off

    await store.send(.newWorktreeTapped(RemoteAppFeatureTests.snapshot().repositories[0]))
    await store.receive(\.quickWorktreeCreated.failure)

    let recorded = events.value.filter { $0.event == "quick_worktree" }
    #expect(recorded.count == 1)
    #expect(recorded.first?.outcome == .failed)
    #expect(recorded.first?.level == .warning)
    #expect(recorded.first?.durationMs != nil)
    #expect(recorded.first?.message == RemoteConnectionError.authenticationRejected.localizedDescription)
  }

  @Test func pushTapAndAnExpiredOpenAreRecorded() async {
    let events = LockIsolated<[ActivityEvent]>([])
    let clock = TestClock()
    let store = TestStore(initialState: RemoteAppFeature.State()) {
      RemoteAppFeature()
    } withDependencies: {
      $0.remoteClient.snapshot = { _ in RemoteAppFeatureTests.snapshot(tabs: []) }
      $0.continuousClock = clock
      $0.activityRecorder = Self.recorder(into: events)
    }
    store.state.$host.withLock { $0 = RemoteAppFeatureTests.host }
    store.exhaustivity = .off

    await store.send(.pushTapped(RemotePushPayload(kind: .finished, worktreeID: "%2Frepo%2Ffeature", surfaceID: "GONE")))
    await store.send(.pendingOpenExpired)

    #expect(events.value.map(\.event) == ["push_tapped", "open_tab"])
    #expect(events.value.first?.attributes == ["kind": "tab"])
    #expect(events.value.last?.outcome == .failed)
    await store.skipInFlightEffects()
  }

  @Test func chatSendRecordsNoPromptText() async {
    let events = LockIsolated<[ActivityEvent]>([])
    var state = ClaudeChatFeature.State(surfaceID: "S1", tabTitle: "claude")
    state.draft = "a secret plan"
    let store = TestStore(initialState: state) {
      ClaudeChatFeature()
    } withDependencies: {
      $0.remoteClient.run = { _, _ in "" }
      $0.activityRecorder = Self.recorder(into: events)
    }
    store.state.$host.withLock { $0 = RemoteAppFeatureTests.host }
    store.exhaustivity = .off(showSkippedAssertions: false)

    await store.send(.sendTapped)
    await store.skipReceivedActions()

    #expect(events.value.map(\.event) == ["chat_send"])
    #expect(events.value.first?.attributes == ["attachments": "0"])
    #expect(events.value.first?.message == nil)
  }

  @Test func commandSummaryStopsBeforeArguments() {
    #expect(
      RemoteConnection.commandSummary("'supacode' 'remote' 'input' '--surface' 'S1' '--text' 'my prompt'")
        == "'supacode' 'remote' 'input'")
    #expect(RemoteConnection.commandSummary("supacode tab send -w x -i secret") == "supacode tab send")
  }
}
