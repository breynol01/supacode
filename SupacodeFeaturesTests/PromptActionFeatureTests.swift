import ComposableArchitecture
import Foundation
import SupacodeFeatures
import SupacodeRemoteKit
import Testing

/// Fork (actionable pushes): a notification button reads the live prompt
/// first and presses a key only while the pushed prompt is still up. Built
/// into both the macOS and the iOS test bundles.
@MainActor
struct PromptActionFeatureTests {
  nonisolated static let surface = "7956E9AF-FFEA-4556-9598-B36295390209"

  nonisolated static let questionScreen = [
    "Which fruit should the demo use?",
    "",
    "❯ 1. Apple",
    "  2. Banana",
    "  3. Cherry",
    "  4. Type something.",
    "",
    "Enter to select · ↑/↓ to navigate · Esc to cancel",
  ]

  nonisolated static func response(screen: [String]) -> String {
    let response = ClaudeSessionResponse(sessionID: "s1", status: "idle", offset: 0, lines: [], screen: screen)
    return String(decoding: try! JSONEncoder().encode(response), as: UTF8.self)
  }

  nonisolated static func request(_ action: RemotePromptAction) -> PromptActionFeature.Request {
    let prompt = RemotePushPrompt(surfaceID: surface, screen: ClaudeScreen(lines: questionScreen), plan: nil)!
    return PromptActionFeature.Request(
      payload: RemotePushPayload(kind: .awaitingInput, worktreeID: "%2Frepo", surfaceID: surface, prompt: prompt),
      action: action)
  }

  nonisolated static let read = "'supacode' 'remote' 'claude' '--surface' '\(surface)' '--since' '\(Int.max)'"

  /// Records what the reducer asked of the app.
  nonisolated struct Recorder: Sendable {
    let commands = LockIsolated<[String]>([])
    let notices = LockIsolated<[PromptActionClient.Notice]>([])
    let removed = LockIsolated<[Set<String>]>([])
  }

  func makeStore(
    clock: TestClock<Duration>,
    recorder: Recorder,
    run: @escaping @Sendable (String) async throws -> String
  ) -> TestStoreOf<PromptActionFeature> {
    TestStore(initialState: PromptActionFeature.State()) {
      PromptActionFeature()
    } withDependencies: {
      $0.continuousClock = clock
      $0.promptActionClient.run = { command in
        recorder.commands.withValue { $0.append(command) }
        return try await run(command)
      }
      $0.promptActionClient.notify = { notice in recorder.notices.withValue { $0.append(notice) } }
      $0.promptActionClient.removeDelivered = { ids in recorder.removed.withValue { $0.append(ids) } }
    }
  }

  @Test func matchingPromptPressesTheChoiceAndClearsItsNotification() async {
    let recorder = Recorder()
    let request = Self.request(.choice(2))
    let promptID = request.payload.prompt!.promptID
    let store = makeStore(clock: TestClock(), recorder: recorder) { command in
      command.contains("'claude'") ? Self.response(screen: Self.questionScreen) : ""
    }
    await store.send(.received(request)) { $0.inFlight = [promptID] }
    await store.receive(\.finished) { $0.inFlight = [] }
    await store.finish()
    #expect(
      recorder.commands.value == [
        Self.read,
        "'supacode' 'remote' 'input' '--surface' '\(Self.surface)' '--key' '2'",
      ])
    #expect(recorder.removed.value == [[promptID]])
    #expect(recorder.notices.value.isEmpty)
  }

  @Test func promptAnsweredElsewherePressesNothingAndSaysPromptChanged() async {
    let recorder = Recorder()
    let request = Self.request(.choice(2))
    // Answered on the Mac: the prompt is gone from the live screen.
    let store = makeStore(clock: TestClock(), recorder: recorder) { _ in
      Self.response(screen: ["> ", "", "? for shortcuts"])
    }
    await store.send(.received(request)) { $0.inFlight = [request.payload.prompt!.promptID] }
    await store.receive(\.finished) { $0.inFlight = [] }
    await store.finish()
    #expect(recorder.commands.value == [Self.read])
    #expect(
      recorder.notices.value == [
        PromptActionClient.Notice(
          title: "Prompt changed",
          body: "Open Supacode to answer.",
          payload: RemotePushPayload(kind: .awaitingInput, worktreeID: "%2Frepo", surfaceID: Self.surface))
      ])
  }

  @Test func aDifferentPromptOnTheSameTabPressesNothing() async {
    let recorder = Recorder()
    let request = Self.request(.choice(2))
    var next = Self.questionScreen
    next[0] = "Which vegetable should the demo use?"
    let screen = next
    let store = makeStore(clock: TestClock(), recorder: recorder) { _ in Self.response(screen: screen) }
    await store.send(.received(request)) { $0.inFlight = [request.payload.prompt!.promptID] }
    await store.receive(\.finished) { $0.inFlight = [] }
    await store.finish()
    #expect(recorder.commands.value == [Self.read])
    #expect(recorder.notices.value.map(\.title) == ["Prompt changed"])
  }

  @Test func otherPicksTheFreeTextChoiceThenSendsTheText() async {
    let recorder = Recorder()
    let clock = TestClock()
    let request = Self.request(.text("Mango"))
    let store = makeStore(clock: clock, recorder: recorder) { command in
      command.contains("'claude'") ? Self.response(screen: Self.questionScreen) : ""
    }
    await store.send(.received(request)) { $0.inFlight = [request.payload.prompt!.promptID] }
    await clock.advance(by: PromptActionFeature.stepDelay)
    await store.receive(\.finished) { $0.inFlight = [] }
    await store.finish()
    #expect(
      recorder.commands.value == [
        Self.read,
        "'supacode' 'remote' 'input' '--surface' '\(Self.surface)' '--key' '4'",
        "'supacode' 'remote' 'input' '--surface' '\(Self.surface)' '--text' 'Mango'",
      ])
    #expect(recorder.notices.value.isEmpty)
  }

  @Test func aReadThatOutlastsTheBackgroundWindowFallsBackWithoutPressing() async {
    let recorder = Recorder()
    let clock = TestClock()
    let request = Self.request(.choice(2))
    let store = makeStore(clock: clock, recorder: recorder) { _ in
      try await Task<String, Never>.never()
    }
    await store.send(.received(request)) { $0.inFlight = [request.payload.prompt!.promptID] }
    await clock.advance(by: PromptActionFeature.timeout)
    await store.receive(\.timedOut) { $0.inFlight = [] }
    await store.finish()
    #expect(recorder.commands.value == [Self.read])
    #expect(recorder.notices.value.map(\.title) == ["Couldn't answer from here"])
  }

  @Test func aFailedReadSaysSoAndPressesNothing() async {
    struct Unreachable: Error {}
    let recorder = Recorder()
    let request = Self.request(.choice(2))
    let store = makeStore(clock: TestClock(), recorder: recorder) { _ in throw Unreachable() }
    await store.send(.received(request)) { $0.inFlight = [request.payload.prompt!.promptID] }
    await store.receive(\.finished) { $0.inFlight = [] }
    await store.finish()
    #expect(recorder.commands.value == [Self.read])
    #expect(recorder.notices.value.map(\.title) == ["Couldn't answer from here"])
  }

  @Test func aSecondTapWhileAnsweringIsDropped() async {
    let recorder = Recorder()
    let clock = TestClock()
    let request = Self.request(.choice(2))
    let store = makeStore(clock: clock, recorder: recorder) { _ in
      try await Task<String, Never>.never()
    }
    await store.send(.received(request)) { $0.inFlight = [request.payload.prompt!.promptID] }
    await store.send(.received(request))
    await clock.advance(by: PromptActionFeature.timeout)
    await store.receive(\.timedOut) { $0.inFlight = [] }
    await store.finish()
    #expect(recorder.commands.value == [Self.read])
  }

  @Test func promptsWhoseTabStoppedWaitingLoseTheirNotification() async {
    let recorder = Recorder()
    let answered = RemotePushPayload(
      kind: .awaitingInput, worktreeID: nil, surfaceID: "S1",
      prompt: RemotePushPrompt(kind: .question, promptID: "a", question: "Pick one", choices: []))
    let waiting = RemotePushPayload(
      kind: .awaitingInput, worktreeID: nil, surfaceID: "S2",
      prompt: RemotePushPrompt(kind: .question, promptID: "b", question: "Pick two", choices: []))
    let store = TestStore(initialState: PromptActionFeature.State()) {
      PromptActionFeature()
    } withDependencies: {
      $0.promptActionClient.deliveredPrompts = { [answered, waiting] }
      $0.promptActionClient.removeDelivered = { ids in recorder.removed.withValue { $0.append(ids) } }
    }
    await store.send(.awaitingSurfacesChanged(["S2"])) { $0.awaitingSurfaceIDs = ["s2"] }
    await store.finish()
    #expect(recorder.removed.value == [["a"]])
    // Same snapshot again: nothing to do.
    await store.send(.awaitingSurfacesChanged(["S2"]))
    await store.finish()
    #expect(recorder.removed.value == [["a"]])
  }

  // MARK: Watch (issue #74 phase 2).

  nonisolated static let multiSelectScreen = [
    "Which toppings?",
    "",
    "❯ 1. [ ] Cheese",
    "  2. [✔] Olives",
    "",
    "Enter to select · Esc to cancel",
  ]

  nonisolated static func key(_ key: String) -> String {
    "'supacode' 'remote' 'input' '--surface' '\(surface)' '--key' '\(key)'"
  }

  @Test func multiSelectTogglesTheBoxesThenMovesOn() async {
    let recorder = Recorder()
    let clock = TestClock()
    let prompt = RemotePushPrompt(
      surfaceID: Self.surface, screen: ClaudeScreen(lines: Self.multiSelectScreen), plan: nil)!
    let request = PromptActionFeature.Request(
      payload: RemotePushPayload(kind: .awaitingInput, worktreeID: nil, surfaceID: Self.surface, prompt: prompt),
      action: .multiSelect([1]), origin: .watch)
    let store = makeStore(clock: clock, recorder: recorder) { command in
      command.contains("'claude'") ? Self.response(screen: Self.multiSelectScreen) : ""
    }
    await store.send(.received(request)) { $0.inFlight = [prompt.promptID] }
    await clock.advance(by: PromptActionFeature.stepDelay * 2)
    await store.receive(\.finished) { $0.inFlight = [] }
    await store.finish()
    #expect(recorder.commands.value == [Self.read, Self.key("1"), Self.key("2"), Self.key("right")])
  }

  @Test func aWatchAnswerThatMissesPostsNoNotification() async {
    let recorder = Recorder()
    var request = Self.request(.choice(2))
    request.origin = .watch
    let store = makeStore(clock: TestClock(), recorder: recorder) { _ in Self.response(screen: []) }
    await store.send(.received(request)) { $0.inFlight = [request.payload.prompt!.promptID] }
    await store.receive(\.finished) { $0.inFlight = [] }
    await store.finish()
    #expect(recorder.commands.value == [Self.read])
    // The watch shows "Prompt changed" itself.
    #expect(recorder.notices.value.isEmpty)
    #expect(recorder.removed.value == [[request.payload.prompt!.promptID]])
  }

  @Test func aSlowReadLeavesNoTimeToPressSoNothingIsPressed() async {
    let recorder = Recorder()
    let clock = TestClock()
    let request = Self.request(.text("Mango"))
    let store = makeStore(clock: clock, recorder: recorder) { command in
      // The read alone takes 8 of the 20 seconds; two more trips would not fit.
      if command.contains("'claude'") { await clock.advance(by: .seconds(8)) }
      return Self.response(screen: Self.questionScreen)
    }
    await store.send(.received(request)) { $0.inFlight = [request.payload.prompt!.promptID] }
    await store.receive(\.finished) { $0.inFlight = [] }
    await store.finish()
    #expect(recorder.commands.value == [Self.read])
    #expect(recorder.notices.value.map(\.title) == ["Couldn't answer from here"])
  }
}
