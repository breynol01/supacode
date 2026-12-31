import ComposableArchitecture
import Foundation
import SupacodeRemoteKit

/// Fork (remote voice): say what to work on; the words become the first message
/// of a new Claude session in the project they name.
@Reducer
struct VoiceSessionFeature {
  @ObservableState
  struct State: Equatable {
    enum Phase: Equatable {
      case starting
      case listening
      /// The microphone is off and the last words are on their way.
      case finishing
      case stopped
      case sending
    }

    var projects: [RemoteProject]
    /// What was heard for certain, and any edits.
    var text = ""
    /// The phrase being heard.
    var partial = ""
    var phase = Phase.starting
    /// A tapped project; outranks the one the words name.
    var chosenProjectID: String?
    var problem: String?
    var sendsWhenFinished = false

    var transcript: String { Self.joined(text, partial) }

    var match: RepositoryMatcher.Match { RepositoryMatcher(projects: projects).match(inTranscript: transcript) }

    var project: RemoteProject? {
      if let chosenProjectID, let project = projects.first(where: { $0.id == chosenProjectID }) { return project }
      if case .confident(let project) = match { return project }
      return nil
    }

    /// Projects to offer while it isn't clear which one is meant.
    var suggestions: [RemoteProject] {
      guard project == nil, !transcript.isEmpty else { return [] }
      if case .ambiguous(let projects) = match { return Array(projects.prefix(4)) }
      return RepositoryMatcher(projects: projects).suggestions(for: transcript, limit: 4)
    }

    var canSend: Bool {
      project != nil && !transcript.isEmpty && (phase == .listening || phase == .stopped)
    }

    static func joined(_ first: String, _ second: String) -> String {
      let second = second.trimmingCharacters(in: .whitespaces)
      if first.isEmpty || second.isEmpty { return first + second }
      return first.last?.isWhitespace == true ? first + second : first + " " + second
    }
  }

  enum Action: BindableAction {
    case binding(BindingAction<State>)
    case task
    case loaded(projects: [RemoteProject], draft: VoiceDraft?)
    case listenTapped
    case stopTapped
    case speech(SpeechClient.Event)
    /// The microphone is off; carries why when it wasn't asked to be.
    case speechEnded(problem: String?)
    case projectTapped(RemoteProject)
    case startOverTapped
    case sendTapped
    case sendFailed(String)
    case closeTapped
    case delegate(Delegate)

    @CasePathable
    enum Delegate: Equatable {
      case started(worktreeID: String)
    }
  }

  @Dependency(\.speechClient) var speechClient
  @Dependency(\.voiceSessionClient) var voiceSessionClient
  @Dependency(\.continuousClock) var clock
  @Dependency(\.dismiss) var dismiss

  /// How long the last words get to arrive after the microphone goes off.
  static let finishTimeout: Duration = .seconds(3)

  private enum CancelID {
    case speech
    case finishing
  }

  var body: some ReducerOf<Self> {
    BindingReducer()
    Reduce { state, action in
      switch action {
      case .binding, .delegate:
        return .none

      case .task:
        return .run { [voiceSessionClient] send in
          await send(.loaded(projects: voiceSessionClient.projects(), draft: voiceSessionClient.draft()))
        }

      case .loaded(let projects, let draft):
        if state.projects.isEmpty { state.projects = projects }
        guard let draft, !draft.text.isEmpty else { return listen(&state) }
        // Words that never reached the Mac: show them instead of talking over them.
        state.text = draft.text
        state.chosenProjectID = draft.projectID
        state.problem = draft.problem
        state.phase = .stopped
        return .none

      case .listenTapped:
        guard state.phase == .stopped else { return .none }
        return listen(&state)

      case .stopTapped:
        guard state.phase == .listening || state.phase == .starting else { return .none }
        return finish(&state)

      case .speech(.listening):
        if state.phase == .starting { state.phase = .listening }
        return .none

      case .speech(.partial(let text)):
        state.partial = text
        return .none

      case .speech(.final(let text)):
        state.text = State.joined(state.text, text)
        state.partial = ""
        return .none

      case .speechEnded(let problem):
        state.text = state.transcript
        state.partial = ""
        state.phase = .stopped
        if let problem { state.problem = problem }
        let stop = Effect<Action>.merge(.cancel(id: CancelID.speech), .cancel(id: CancelID.finishing))
        guard state.sendsWhenFinished else { return stop }
        state.sendsWhenFinished = false
        return .concatenate(stop, start(&state))

      case .projectTapped(let project):
        state.chosenProjectID = project.id
        return .none

      case .startOverTapped:
        guard state.phase == .stopped else { return .none }
        state.text = ""
        state.chosenProjectID = nil
        return .concatenate(.run { [voiceSessionClient] _ in await voiceSessionClient.saveDraft(nil) }, listen(&state))

      case .sendTapped:
        guard state.canSend, let project = state.project else { return .none }
        // The last words must not move it to another project.
        state.chosenProjectID = project.id
        state.problem = nil
        guard state.phase == .listening else { return start(&state) }
        state.sendsWhenFinished = true
        return finish(&state)

      case .sendFailed(let problem):
        state.phase = .stopped
        state.problem = problem
        return .none

      case .closeTapped:
        guard state.phase != .sending else { return .none }
        // Kept, so a slip of the thumb doesn't lose a long message.
        let text = state.transcript
        let draft = text.isEmpty ? nil : VoiceDraft(text: text, projectID: state.chosenProjectID)
        return .merge(
          .cancel(id: CancelID.speech), .cancel(id: CancelID.finishing),
          .run { [voiceSessionClient, dismiss] _ in
            await voiceSessionClient.saveDraft(draft)
            await dismiss()
          })
      }
    }
  }

  private func listen(_ state: inout State) -> Effect<Action> {
    state.phase = .starting
    state.problem = nil
    let vocabulary = state.projects.map(\.name)
    return .run { [speechClient] send in
      do {
        for try await event in speechClient.listen(vocabulary) { await send(.speech(event)) }
        await send(.speechEnded(problem: nil))
      } catch is CancellationError {
      } catch {
        await send(.speechEnded(problem: error.localizedDescription))
      }
    }
    .cancellable(id: CancelID.speech, cancelInFlight: true)
  }

  private func finish(_ state: inout State) -> Effect<Action> {
    // Nothing was heard yet, and the microphone may still be waiting for permission.
    guard state.phase == .listening else { return .send(.speechEnded(problem: nil)) }
    state.phase = .finishing
    return .run { [speechClient, clock] send in
      await speechClient.stop()
      try await clock.sleep(for: Self.finishTimeout)
      await send(.speechEnded(problem: nil))
    }
    .cancellable(id: CancelID.finishing, cancelInFlight: true)
  }

  private func start(_ state: inout State) -> Effect<Action> {
    guard let project = state.project else { return .none }
    state.phase = .sending
    let text = state.text
    return .run { send in
      do {
        let worktreeID = try await SpokenSession().start(
          projectID: project.id, projectName: project.name, prompt: text)
        await send(.delegate(.started(worktreeID: worktreeID)))
      } catch {
        await send(.sendFailed(error.localizedDescription))
      }
    }
  }
}
