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
    /// "Your move" items being ticked or dropped on the Mac right now.
    var updatingHumans: Set<SidePanel.HumanTask.ID> = []

    init(surfaceID: String, title: String) {
      self.surfaceID = surfaceID
      self.title = title
    }
  }

  enum Action {
    case task
    case poll
    case response(Result<SidePanel, any Error>)
    /// Tap: marks a "Your move" item done, as `/done <id>` would on the Mac.
    case humanTapped(SidePanel.HumanTask.ID)
    /// Swipe: drops an item that no longer applies (`/done drop <id>`).
    case humanDropped(SidePanel.HumanTask.ID)
    case humanUpdated(SidePanel.HumanTask.ID, status: String, Result<Void, any Error>)
  }

  enum HumanError: LocalizedError, Equatable {
    case claudeIsAsking
    case noSession

    var errorDescription: String? {
      switch self {
      case .claudeIsAsking: "Claude is asking you something in this tab. Answer it first, then tick the item."
      case .noSession: "Claude Code isn't running in this tab, so the item can't be ticked."
      }
    }
  }

  @Dependency(\.remoteClient) var remoteClient
  @Dependency(\.continuousClock) var clock

  static let pollInterval: Duration = .seconds(2)

  private enum CancelID: Hashable {
    case polling
    case poll
    case human(SidePanel.HumanTask.ID)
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

      case .humanTapped(let id):
        return updateHuman(&state, id: id, status: "done")

      case .humanDropped(let id):
        return updateHuman(&state, id: id, status: "dropped")

      case .humanUpdated(let id, let status, .success):
        state.updatingHumans.remove(id)
        state.error = nil
        // Show it right away; the next poll brings the Mac's copy.
        if let index = state.panel?.humans?.firstIndex(where: { $0.id == id }) {
          state.panel?.humans?[index].status = status
        }
        return .send(.poll)

      case .humanUpdated(let id, _, .failure(let error)):
        state.updatingHumans.remove(id)
        state.error = error.localizedDescription
        return .none
      }
    }
  }

  /// Types `/done [drop] <id>` into the tab, the sidebar mod's own command, so
  /// the Mac panel and the agent both learn about it. Checks the tab's screen
  /// first: typed text would otherwise answer an open question or permission
  /// prompt.
  private func updateHuman(_ state: inout State, id: SidePanel.HumanTask.ID, status: String) -> Effect<Action> {
    guard !state.updatingHumans.contains(id), SidePanel.HumanTask.isTickable(id) else { return .none }
    state.updatingHumans.insert(id)
    let host = state.host
    let commands = host.commands
    // The panel is its own split pane; `/done` goes to the Claude tab whose
    // session the panel shows. Older panels carry no session ID: try the pane.
    let sessionID = state.panel?.sessionId
    let paneSurface = state.surfaceID
    let text = status == "dropped" ? "/done drop \(id)" : "/done \(id)"
    return .run { [remoteClient] send in
      let result = await Result {
        var surface = paneSurface
        if let sessionID, !sessionID.isEmpty {
          let resolved = try await remoteClient.run(commands.claudeSurface(sessionID: sessionID), host)
            .trimmingCharacters(in: .whitespacesAndNewlines)
          guard UUID(uuidString: resolved) != nil else { throw HumanError.noSession }
          surface = resolved
        }
        let output = try await remoteClient.run(commands.claudeSession(surfaceID: surface, since: Int.max), host)
        let session = try RemoteCoding.decoder().decode(ClaudeSessionResponse.self, from: Data(output.utf8))
        guard session.sessionID != nil else { throw HumanError.noSession }
        guard ClaudeScreen(lines: session.screen ?? []).choices.isEmpty else { throw HumanError.claudeIsAsking }
        _ = try await remoteClient.run(commands.claudeInput(surfaceID: surface, text: text), host)
      }
      await send(.humanUpdated(id, status: status, result))
    }
    .cancellable(id: CancelID.human(id), cancelInFlight: true)
  }
}
