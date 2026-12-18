import ComposableArchitecture
import Foundation
import SupacodeFeatures
import SupacodeRemoteKit
import SupacodeWatchKit
import Testing

/// Fork (watch app, issue #74 phase 2): the watch's "Waiting on you" list.
/// Built into the macOS and iOS test bundles; the reducer is the same one the
/// watch runs.
@MainActor
struct WatchAppFeatureTests {
  nonisolated static let entry = RemoteWatchPrompt(
    surfaceID: "00000000-0000-0000-0000-0000000000B1",
    worktreeID: "%2Frepo%2Ffeature",
    title: "feature · Claude Code",
    prompt: RemotePushPrompt(
      kind: .question, promptID: "00000000000000aa", question: "Which toppings?",
      choices: [
        .init(number: 1, label: "Cheese", description: "Melted.", isChecked: false),
        .init(number: 2, label: "Olives", isChecked: true),
      ],
      isMultiSelect: true),
    acceptsText: false
  )

  func makeStore(
    clock: TestClock<Duration> = TestClock(),
    sent: LockIsolated<[RemoteWatchMessage]>,
    reachable: Bool = true
  ) -> TestStoreOf<WatchAppFeature> {
    var state = WatchAppFeature.State()
    state.prompts = [Self.entry]
    return TestStore(initialState: state) {
      WatchAppFeature()
    } withDependencies: {
      $0.continuousClock = clock
      $0.watchRelayClient.send = { message in
        sent.withValue { $0.append(message) }
        return reachable
      }
    }
  }

  nonisolated static var answer: RemoteWatchMessage {
    .answer(
      RemoteWatchAnswer(
        surfaceID: entry.surfaceID, worktreeID: entry.worktreeID, promptID: entry.id, kind: .question,
        action: .multiSelect([1, 2])))
  }

  @Test func openingAsksThePhoneForTheListAndShowsWhatComesBack() async {
    let sent = LockIsolated<[RemoteWatchMessage]>([])
    let store = TestStore(initialState: WatchAppFeature.State()) {
      WatchAppFeature()
    } withDependencies: {
      $0.watchRelayClient.messages = { AsyncStream { $0.yield(.prompts([Self.entry])); $0.finish() } }
      $0.watchRelayClient.send = { message in
        sent.withValue { $0.append(message) }
        return true
      }
    }
    store.exhaustivity = .off
    await store.send(.task)
    await store.finish()
    await store.skipReceivedActions()
    #expect(store.state.prompts == [Self.entry])
    #expect(store.state.isLoading == false)
    #expect(sent.value == [.listRequest])
  }

  @Test func aSentAnswerClearsThePrompt() async {
    let sent = LockIsolated<[RemoteWatchMessage]>([])
    let store = makeStore(sent: sent)
    await store.send(.promptSelected(Self.entry.id)) { $0.selectedPromptID = Self.entry.id }
    await store.send(.answerTapped(promptID: Self.entry.id, .multiSelect([1, 2]))) {
      $0.answeringPromptID = Self.entry.id
    }
    // A second tap while the first is out goes nowhere.
    await store.send(.answerTapped(promptID: Self.entry.id, .multiSelect([1])))
    await store.send(.message(.outcome(RemoteWatchOutcome(promptID: Self.entry.id, result: .sent)))) {
      $0.answeringPromptID = nil
      $0.selectedPromptID = nil
      $0.prompts = []
    }
    await store.finish()
    #expect(sent.value == [Self.answer])
  }

  @Test func aStalePromptSaysPromptChanged() async {
    let store = makeStore(sent: LockIsolated([]))
    await store.send(.answerTapped(promptID: Self.entry.id, .multiSelect([1, 2]))) {
      $0.answeringPromptID = Self.entry.id
    }
    await store.send(.message(.outcome(RemoteWatchOutcome(promptID: Self.entry.id, result: .changed)))) {
      $0.answeringPromptID = nil
      $0.prompts = []
      $0.notice = "Prompt changed"
    }
    await store.send(.noticeDismissed) { $0.notice = nil }
    await store.finish()
  }

  @Test func aPromptAnsweredElsewhereLeavesItsOpenDetail() async {
    let store = makeStore(sent: LockIsolated([]))
    await store.send(.promptSelected(Self.entry.id)) { $0.selectedPromptID = Self.entry.id }
    await store.send(.message(.prompts([]))) {
      $0.prompts = []
      $0.selectedPromptID = nil
      $0.notice = "Prompt changed"
    }
  }

  @Test func noWordFromThePhoneTimesOutOnTheClock() async {
    let clock = TestClock()
    let store = makeStore(clock: clock, sent: LockIsolated([]))
    await store.send(.answerTapped(promptID: Self.entry.id, .multiSelect([1, 2]))) {
      $0.answeringPromptID = Self.entry.id
    }
    await clock.advance(by: WatchAppFeature.answerTimeout)
    await store.receive(\.answerTimedOut) {
      $0.answeringPromptID = nil
      $0.notice = "Couldn't answer from here"
    }
    // A late outcome for a request that was given up on changes nothing.
    await store.send(.message(.outcome(RemoteWatchOutcome(promptID: Self.entry.id, result: .sent))))
  }

  @Test func anUnreachablePhoneSaysSo() async {
    let store = makeStore(sent: LockIsolated([]), reachable: false)
    await store.send(.answerTapped(promptID: Self.entry.id, .multiSelect([1, 2]))) {
      $0.answeringPromptID = Self.entry.id
    }
    await store.receive(\.sendFailed) {
      $0.answeringPromptID = nil
      $0.notice = "iPhone not reachable"
    }
    await store.finish()
  }
}
