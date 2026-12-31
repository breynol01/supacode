import ComposableArchitecture
import Foundation
import Sharing
import SupacodeRemoteKit
import Testing

@testable import SupacodeRemote

/// Fork (remote voice): the voice screen.
@MainActor
struct VoiceSessionFeatureTests {
  nonisolated static let projects = ["orchard", "acme-website", "acme-ledger"].map(SpokenSessionTests.project)

  let speech = AsyncThrowingStream<SpeechClient.Event, any Error>.makeStream()
  let commands = LockIsolated<[String]>([])
  let draft = LockIsolated<VoiceDraft?>(nil)
  let clock = TestClock()

  private func makeStore(failing: Bool = false) -> TestStoreOf<VoiceSessionFeature> {
    let storage = FileStorageKeyHost.storage()
    let store = TestStore(initialState: VoiceSessionFeature.State(projects: Self.projects)) {
      VoiceSessionFeature()
    } withDependencies: {
      $0.defaultFileStorage = storage
      $0.defaultAppStorage = .inMemory
      $0.continuousClock = clock
      $0.speechClient = SpeechClient(listen: { [speech] _ in speech.stream }, stop: {})
      $0.voiceSessionClient.draft = { [draft] in draft.value }
      $0.voiceSessionClient.saveDraft = { [draft] in draft.setValue($0) }
      $0.activityRecorder = ActivityRecorder { _ in }
      $0.dismiss = DismissEffect {}
      $0.remoteClient.runInBackground = { [commands] command, _ in
        commands.withValue { $0.append(command) }
        if failing { throw RemoteConnectionError.authenticationRejected }
        if command.contains("'upload'") { return "/inbox/prompt.txt" }
        return command.contains("worktree-new") ? "/repo/feature" : ""
      }
    }
    store.exhaustivity = .off
    return store
  }

  /// A store that is listening and has heard `words`.
  private func listening(to words: String, failing: Bool = false) async -> TestStoreOf<VoiceSessionFeature> {
    let store = makeStore(failing: failing)
    await store.send(.task)
    await store.receive(\.loaded) { $0.phase = .starting }
    speech.continuation.yield(.listening)
    await store.receive(\.speech) { $0.phase = .listening }
    speech.continuation.yield(.final(words))
    await store.receive(\.speech) { $0.text = words }
    return store
  }

  private var uploaded: String? {
    commands.value.first?.split(separator: "'").last.flatMap { Data(base64Encoded: String($0)) }
      .map { String(decoding: $0, as: UTF8.self) }
  }

  @Test func aNamedProjectSendsEveryWordAndOpensTheSession() async {
    let store = await listening(to: "In the orchard project,")
    speech.continuation.yield(.partial("fix the ret"))
    await store.receive(\.speech) { $0.partial = "fix the ret" }
    #expect(store.state.project?.name == "orchard")

    await store.send(.sendTapped) { $0.phase = .finishing }
    // The words still on their way are part of the message.
    speech.continuation.yield(.final("fix the retry"))
    speech.continuation.finish()
    await store.receive(\.speechEnded) { $0.phase = .sending }
    await store.receive(\.delegate.started, "%2Frepo%2Ffeature")
    #expect(uploaded == "In the orchard project, fix the retry")
    #expect(draft.value == nil)
  }

  @Test func lastWordsThatNeverArriveDontBlockSending() async {
    let store = await listening(to: "In the orchard project")
    speech.continuation.yield(.partial("fix it"))
    await store.receive(\.speech)
    await store.send(.sendTapped) { $0.phase = .finishing }
    await clock.advance(by: VoiceSessionFeature.finishTimeout)
    await store.receive(\.delegate.started)
    #expect(uploaded == "In the orchard project fix it")
  }

  @Test func anUnclearProjectBlocksSendingUntilOneIsTapped() async {
    let store = await listening(to: "In the acme project, update the footer")
    #expect(store.state.canSend == false)
    #expect(store.state.suggestions.map(\.name).sorted() == ["acme-ledger", "acme-website"])
    await store.send(.sendTapped)
    #expect(commands.value.isEmpty)

    await store.send(.projectTapped(Self.projects[1]))
    #expect(store.state.canSend)
    #expect(store.state.suggestions.isEmpty)
    await store.send(.closeTapped)
  }

  @Test func aFailedSendKeepsTheWords() async {
    let store = await listening(to: "In the orchard project, fix it", failing: true)
    await store.send(.sendTapped)
    speech.continuation.finish()
    await store.receive(\.sendFailed) { $0.phase = .stopped }
    #expect(store.state.text == "In the orchard project, fix it")
    #expect(store.state.problem?.isEmpty == false)
    #expect(store.state.canSend)
    #expect(draft.value?.text == "In the orchard project, fix it")
  }

  @Test func savedWordsAreShownInsteadOfListening() async {
    draft.setValue(VoiceDraft(text: "Fix it", projectID: Self.projects[0].id, problem: "The Mac was asleep."))
    let store = makeStore()
    await store.send(.task)
    await store.receive(\.loaded) {
      $0.text = "Fix it"
      $0.phase = .stopped
      $0.problem = "The Mac was asleep."
    }
    #expect(store.state.project?.name == "orchard")
    #expect(store.state.canSend)
  }

  @Test func closingKeepsTheWordsForNextTime() async {
    let store = await listening(to: "A long thought")
    await store.send(.closeTapped)
    await store.finish()
    #expect(draft.value?.text == "A long thought")
  }

  @Test func withoutAMicrophoneTheMessageCanBeTyped() async {
    let store = makeStore()
    await store.send(.task)
    await store.receive(\.loaded)
    speech.continuation.finish(throwing: SpeechProblem.microphoneOff)
    await store.receive(\.speechEnded) { $0.phase = .stopped }
    #expect(store.state.problem == SpeechProblem.microphoneOff.errorDescription)
    await store.send(.binding(.set(\.text, "In orchard, fix it")))
    #expect(store.state.canSend)
  }
}

/// File storage that already knows a Mac.
private enum FileStorageKeyHost {
  static func storage() -> FileStorage {
    let storage = FileStorage.inMemory
    withDependencies {
      $0.defaultFileStorage = storage
    } operation: {
      @Shared(.hostConfig) var host
      $host.withLock { $0 = SessionLauncherTests.host }
    }
    return storage
  }
}
