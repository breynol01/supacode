import ComposableArchitecture
import Foundation
import SupacodeRemoteKit

/// Fork (watch app, issue #74 phase 2): the watch's "Waiting on you" list.
///
/// The watch shows what the phone last read and asks the phone to answer. It
/// never decides whether a prompt is still up: the phone re-reads the screen
/// and reports `changed` when it is not.
@Reducer
public struct WatchAppFeature {
  @ObservableState
  public struct State: Equatable {
    public var prompts: IdentifiedArrayOf<RemoteWatchPrompt> = []
    public var isLoading = false
    /// The prompt whose detail is open.
    public var selectedPromptID: String?
    /// The prompt an answer is out for; its buttons are disabled.
    public var answeringPromptID: String?
    /// Why the last request went nowhere ("Prompt changed", …).
    public var notice: String?

    public init() {}
  }

  public enum Action {
    case task
    case refresh
    case message(RemoteWatchMessage)
    case sendFailed(answering: String?)
    case promptSelected(String?)
    case answerTapped(promptID: String, RemotePromptAction)
    case answerTimedOut(String)
    case noticeDismissed
  }

  @Dependency(\.watchRelayClient) var relay
  @Dependency(\.continuousClock) var clock

  /// A little past the phone's own limit (`PromptActionFeature.timeout`, 20s),
  /// so the phone's verdict wins when it has one.
  public static let answerTimeout: Duration = .seconds(25)

  public static let changedNotice = "Prompt changed"
  public static let failedNotice = "Couldn't answer from here"
  public static let unreachableNotice = "iPhone not reachable"

  private enum CancelID: Hashable {
    case messages
    case answerTimeout
  }

  public init() {}

  public var body: some ReducerOf<Self> {
    Reduce { state, action in
      switch action {
      case .task:
        return .merge(
          .run { [relay] send in
            for await message in relay.messages() { await send(.message(message)) }
          }
          .cancellable(id: CancelID.messages, cancelInFlight: true),
          .send(.refresh)
        )

      case .refresh:
        state.isLoading = true
        return .run { [relay] send in
          if await !relay.send(.listRequest) { await send(.sendFailed(answering: nil)) }
        }

      case .message(.prompts(let prompts)):
        state.isLoading = false
        state.prompts = IdentifiedArray(prompts, uniquingIDsWith: { first, _ in first })
        // Answered somewhere else while its detail was open.
        if let selected = state.selectedPromptID, state.prompts[id: selected] == nil,
          state.answeringPromptID != selected
        {
          state.selectedPromptID = nil
          state.notice = Self.changedNotice
        }
        return .none

      case .message(.outcome(let outcome)):
        guard state.answeringPromptID == outcome.promptID else { return .none }
        state.answeringPromptID = nil
        switch outcome.result {
        case .sent:
          state.prompts.remove(id: outcome.promptID)
          if state.selectedPromptID == outcome.promptID { state.selectedPromptID = nil }
        case .changed:
          state.prompts.remove(id: outcome.promptID)
          if state.selectedPromptID == outcome.promptID { state.selectedPromptID = nil }
          state.notice = Self.changedNotice
        case .failed, .timedOut:
          state.notice = Self.failedNotice
        }
        return .cancel(id: CancelID.answerTimeout)

      case .message(.listRequest), .message(.answer):
        return .none

      case .sendFailed(let answering):
        state.isLoading = false
        if let answering, state.answeringPromptID == answering { state.answeringPromptID = nil }
        state.notice = Self.unreachableNotice
        return answering == nil ? .none : .cancel(id: CancelID.answerTimeout)

      case .promptSelected(let promptID):
        state.selectedPromptID = promptID
        return .none

      case .answerTapped(let promptID, let action):
        guard state.answeringPromptID == nil, let entry = state.prompts[id: promptID] else { return .none }
        state.answeringPromptID = promptID
        state.notice = nil
        let answer = RemoteWatchAnswer(
          surfaceID: entry.surfaceID,
          worktreeID: entry.worktreeID,
          promptID: promptID,
          kind: entry.prompt.kind,
          action: action
        )
        return .merge(
          .run { [relay] send in
            if await !relay.send(.answer(answer)) { await send(.sendFailed(answering: promptID)) }
          },
          .run { [clock] send in
            try await clock.sleep(for: Self.answerTimeout)
            await send(.answerTimedOut(promptID))
          }
          .cancellable(id: CancelID.answerTimeout, cancelInFlight: true)
        )

      case .answerTimedOut(let promptID):
        guard state.answeringPromptID == promptID else { return .none }
        state.answeringPromptID = nil
        state.notice = Self.failedNotice
        return .none

      case .noticeDismissed:
        state.notice = nil
        return .none
      }
    }
  }
}
