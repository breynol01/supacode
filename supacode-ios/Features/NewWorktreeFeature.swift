import ComposableArchitecture
import Foundation
import SupacodeRemoteKit

/// "New Worktree" sheet: mirrors the Mac's creation options that make sense
/// from a phone, then runs `supacode repo worktree-new … --background`.
@Reducer
struct NewWorktreeFeature {
  @ObservableState
  struct State: Equatable {
    let repositoryID: String
    let repositoryName: String
    var branch = ""
    var base = ""
    var fetch = true
    var pin = false
    var isSubmitting = false
    var errorMessage: String?
    @Shared(.hostConfig) var host
  }

  enum Action: BindableAction {
    case binding(BindingAction<State>)
    case submitTapped
    case response(Result<String, any Error>)
    case delegate(Delegate)

    @CasePathable
    enum Delegate: Equatable {
      /// The CLI printed the new worktree's ID (snapshot form).
      case created(worktreeID: String)
    }
  }

  @Dependency(\.remoteClient) var remoteClient

  var body: some ReducerOf<Self> {
    BindingReducer()
    Reduce { state, action in
      switch action {
      case .binding:
        return .none

      case .submitTapped:
        guard !state.isSubmitting else { return .none }
        state.isSubmitting = true
        state.errorMessage = nil
        let host = state.host
        let command = host.commands.newWorktree(
          .init(
            repositoryID: state.repositoryID,
            branch: state.branch,
            base: state.base,
            fetch: state.fetch,
            pin: state.pin
          )
        )
        return .run { send in
          await send(.response(Result { try await remoteClient.run(command, host) }))
        }

      case .response(.success(let output)):
        state.isSubmitting = false
        return .send(.delegate(.created(worktreeID: Self.snapshotWorktreeID(fromOutput: output))))

      case .response(.failure(let error)):
        state.isSubmitting = false
        state.errorMessage = error.localizedDescription
        return .none

      case .delegate:
        return .none
      }
    }
  }

  /// The CLI prints the raw ID; the snapshot uses the percent-encoded form.
  static func snapshotWorktreeID(fromOutput output: String) -> String {
    let rawID = output.split(separator: "\n").last.map(String.init) ?? output
    let encoded = rawID.addingPercentEncoding(withAllowedCharacters: idAllowedCharacters) ?? rawID
    return rawID.contains("%") ? rawID : encoded
  }

  /// Matches the Mac's `WorktreeStatusQueryResponse.idAllowedCharacters`.
  static let idAllowedCharacters = CharacterSet.urlPathAllowed.subtracting(.init(charactersIn: "/"))
}
