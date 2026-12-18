import ComposableArchitecture
import Foundation
import SupacodeFeatures
import SupacodeRemoteKit
import SupacodeWatchKit
import Testing

/// Fork (watch app, issue #74 phase 2): the phone reads what is waiting for
/// the watch and turns a watch answer into a `PromptActionFeature.Request`.
/// Built into both the macOS and the iOS test bundles.
@MainActor
struct WatchRelayFeatureTests {
  nonisolated static let surface = "00000000-0000-0000-0000-0000000000B1"

  nonisolated static let questionScreen = [
    "Which fruit should the demo use?",
    "",
    "❯ 1. Apple",
    "     Crisp and common.",
    "  2. Banana",
    "  3. Type something.",
    "",
    "Enter to select · ↑/↓ to navigate · Esc to cancel",
  ]

  nonisolated static func snapshot(awaiting: Bool = true) -> RemoteSnapshot {
    let agent = RemoteAgent(agent: "claude", displayName: "Claude Code", activity: awaiting ? .awaitingInput : .busy)
    let tab = RemoteTab(
      id: "00000000-0000-0000-0000-0000000000A1", title: "claude", kind: .terminal, isFocused: true,
      surfaceID: surface, agents: [agent])
    return RemoteSnapshot(
      hostName: "Test Mac",
      generatedAt: Date(timeIntervalSince1970: 0),
      repositories: [
        RemoteRepository(
          id: "%2Frepo", name: "repo", path: "/repo", remoteHost: nil, isGitRepository: true,
          worktrees: [
            RemoteWorktree(
              id: "%2Frepo%2Ffeature", name: "feature", detail: "", status: .pinned, isFocused: false,
              isMissing: false, agents: [agent], isWorking: false, hasError: false, backgroundCommands: [],
              tabs: [tab])
          ])
      ])
  }

  nonisolated static func json<Value: Encodable>(_ value: Value) -> String {
    String(decoding: try! RemoteCoding.encoder().encode(value), as: UTF8.self)
  }

  nonisolated static func session(_ screen: [String]) -> String {
    json(ClaudeSessionResponse(sessionID: "s1", status: "idle", offset: 0, lines: [], screen: screen))
  }

  nonisolated static var prompt: RemotePushPrompt {
    RemotePushPrompt(surfaceID: surface, screen: ClaudeScreen(lines: questionScreen), plan: nil, detail: .relay)!
  }

  nonisolated static var listed: RemoteWatchPrompt {
    RemoteWatchPrompt(
      surfaceID: surface, worktreeID: "%2Frepo%2Ffeature", title: "feature · Claude Code", prompt: prompt,
      acceptsText: true)
  }

  nonisolated struct Recorder: Sendable {
    let commands = LockIsolated<[String]>([])
    let sent = LockIsolated<[RemoteWatchMessage]>([])
    let removed = LockIsolated<[Set<String>]>([])
  }

  func makeStore(
    recorder: Recorder,
    clock: TestClock<Duration> = TestClock(),
    watchInstalled: Bool = true,
    delivered: [RemotePushPayload] = [],
    screen: [String] = WatchRelayFeatureTests.questionScreen
  ) -> TestStoreOf<WatchRelayFeature> {
    TestStore(initialState: WatchRelayFeature.State()) {
      WatchRelayFeature()
    } withDependencies: {
      $0.continuousClock = clock
      $0.watchRelayClient.isAvailable = { watchInstalled }
      $0.watchRelayClient.send = { message in
        recorder.sent.withValue { $0.append(message) }
        return true
      }
      $0.promptActionClient.run = { command in
        recorder.commands.withValue { $0.append(command) }
        return command.contains("'snapshot'") ? Self.json(Self.snapshot()) : Self.session(screen)
      }
      $0.promptActionClient.deliveredPrompts = { delivered }
      $0.promptActionClient.removeDelivered = { ids in recorder.removed.withValue { $0.append(ids) } }
    }
  }

  @Test func aListRequestReadsEveryWaitingTabAndTellsTheWatch() async {
    let recorder = Recorder()
    let store = makeStore(recorder: recorder)
    await store.send(.message(.listRequest))
    await store.receive(\.promptsLoaded) { $0.prompts = [Self.listed] }
    await store.finish()
    #expect(
      recorder.commands.value == [
        "'supacode' 'remote' 'snapshot'",
        "'supacode' 'remote' 'claude' '--surface' '\(Self.surface)' '--since' '\(Int.max)'",
      ])
    #expect(recorder.sent.value == [.prompts([Self.listed])])
    #expect(Self.listed.prompt.choices.first?.description == "Crisp and common.")
  }

  @Test func aPolledSnapshotRepublishesOnlyWhenTheWaitingTabsChange() async {
    let recorder = Recorder()
    let store = makeStore(recorder: recorder)
    let waiting = WatchRelayFeature.waiting(in: Self.snapshot())
    #expect(waiting.map(\.title) == ["feature · Claude Code"])
    await store.send(.snapshotReceived(Self.snapshot())) { $0.waiting = waiting }
    await store.receive(\.promptsLoaded) { $0.prompts = [Self.listed] }
    await store.send(.snapshotReceived(Self.snapshot()))
    await store.finish()
    // No snapshot command: the app had already polled it.
    #expect(recorder.commands.value.count == 1)
    await store.send(.snapshotReceived(Self.snapshot(awaiting: false))) { $0.waiting = [] }
    await store.receive(\.promptsLoaded) { $0.prompts = [] }
    await store.finish()
    #expect(recorder.sent.value == [.prompts([Self.listed]), .prompts([])])
  }

  @Test func pollingReadsNoScreensWithoutAWatch() async {
    let recorder = Recorder()
    let store = makeStore(recorder: recorder, watchInstalled: false)
    await store.send(.snapshotReceived(Self.snapshot())) {
      $0.waiting = WatchRelayFeature.waiting(in: Self.snapshot())
    }
    await store.finish()
    #expect(recorder.commands.value.isEmpty)
    #expect(recorder.sent.value.isEmpty)
  }

  @Test func aNotificationForAPromptNoLongerOnScreenIsRemoved() async {
    let recorder = Recorder()
    let stale = RemotePushPayload(
      kind: .awaitingInput, worktreeID: nil, surfaceID: Self.surface.uppercased(),
      prompt: RemotePushPrompt(kind: .question, promptID: "stale", question: "An earlier question", choices: []))
    let current = RemotePushPayload(
      kind: .awaitingInput, worktreeID: nil, surfaceID: Self.surface, prompt: Self.prompt)
    let elsewhere = RemotePushPayload(
      kind: .awaitingInput, worktreeID: nil, surfaceID: "unread-surface",
      prompt: RemotePushPrompt(kind: .question, promptID: "unread", question: "Another tab", choices: []))
    let store = makeStore(recorder: recorder, delivered: [stale, current, elsewhere])
    await store.send(.message(.listRequest))
    await store.receive(\.promptsLoaded) { $0.prompts = [Self.listed] }
    await store.finish()
    #expect(recorder.removed.value == [["stale"]])
  }

  @Test func aWatchAnswerBecomesAPromptActionRequest() async {
    let store = makeStore(recorder: Recorder())
    let answer = RemoteWatchAnswer(
      surfaceID: Self.surface, worktreeID: "%2Frepo%2Ffeature", promptID: Self.prompt.promptID, kind: .question,
      action: .choice(2))
    let request = PromptActionFeature.Request(
      payload: RemotePushPayload(
        kind: .awaitingInput, worktreeID: "%2Frepo%2Ffeature", surfaceID: Self.surface,
        prompt: RemotePushPrompt(kind: .question, promptID: Self.prompt.promptID, question: nil, choices: [])),
      action: .choice(2), origin: .watch)
    await store.send(.message(.answer(answer)))
    // Only the identity travels: the phone reads the live screen before any key.
    await store.receive(\.delegate.answer, request)
    await store.finish()
  }

  @Test func theOutcomeGoesBackAndTheListIsReadAgainOnceTheScreenSettles() async {
    let recorder = Recorder()
    let clock = TestClock()
    let store = makeStore(recorder: recorder, clock: clock)
    await store.send(.answered(promptID: "abc", .changed))
    await clock.advance(by: WatchRelayFeature.settleDelay)
    await store.receive(\.promptsLoaded) { $0.prompts = [Self.listed] }
    await store.finish()
    #expect(
      recorder.sent.value == [
        .outcome(RemoteWatchOutcome(promptID: "abc", result: .changed)),
        .prompts([Self.listed]),
      ])
  }

  @Test func aTimedOutAnswerIsReportedAsSuch() async {
    let recorder = Recorder()
    let clock = TestClock()
    let store = makeStore(recorder: recorder, clock: clock)
    await store.send(.answered(promptID: "abc", .timedOut))
    await clock.advance(by: WatchRelayFeature.settleDelay)
    await store.receive(\.promptsLoaded) { $0.prompts = [Self.listed] }
    await store.finish()
    #expect(recorder.sent.value.first == .outcome(RemoteWatchOutcome(promptID: "abc", result: .timedOut)))
  }
}
