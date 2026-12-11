import ComposableArchitecture
import Foundation
import SupacodeRemoteKit

/// Fork (remote pager): the Claude Code sidebar mod's `/side` panel, drawn
/// natively from the JSON the tab publishes (`supacode remote view`) instead
/// of mirroring its box-drawn terminal text.
@Reducer
struct SidePanelFeature {
  @ObservableState
  struct State: Equatable {
    @Shared(.hostConfig) var host
    var surfaceID: String
    var title: String
    var panel: SidePanel?
    var error: String?
    var hasLoaded = false

    init(surfaceID: String, title: String) {
      self.surfaceID = surfaceID
      self.title = title
    }
  }

  enum Action {
    case task
    case poll
    case response(Result<SidePanel, any Error>)
  }

  @Dependency(\.remoteClient) var remoteClient
  @Dependency(\.continuousClock) var clock

  static let pollInterval: Duration = .seconds(2)

  private enum CancelID {
    case polling
    case poll
  }

  var body: some ReducerOf<Self> {
    Reduce { state, action in
      switch action {
      case .task:
        return .run { [clock] send in
          await send(.poll)
          for await _ in clock.timer(interval: Self.pollInterval) {
            await send(.poll)
          }
        }
        .cancellable(id: CancelID.polling, cancelInFlight: true)

      case .poll:
        let command = state.host.commands.view(surfaceID: state.surfaceID)
        let host = state.host
        return .run { [remoteClient] send in
          await send(
            .response(
              Result {
                let output = try await remoteClient.run(command, host)
                return try RemoteCoding.decoder().decode(SidePanel.self, from: Data(output.utf8))
              }))
        }
        .cancellable(id: CancelID.poll, cancelInFlight: true)

      case .response(.success(let panel)):
        state.hasLoaded = true
        state.error = nil
        state.panel = panel
        return .none

      case .response(.failure(let error)):
        state.hasLoaded = true
        // Keep the last panel on screen; a dropped poll shouldn't blank it.
        state.error = error.localizedDescription
        return .none
      }
    }
  }
}
