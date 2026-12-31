import ComposableArchitecture
import Foundation
import SupacodeRemoteKit

/// Fork (shared Claude panel): the Claude Code sidebar mod's panel (plan,
/// tasks, "Your move", files, context), shared by the Mac inspector and the
/// iOS companion. Every step is a Supacode CLI command line
/// (`RemoteCommandBuilder`); each app only says how to run one
/// (`SidePanelClient`): the Mac runs its bundled CLI, the phone runs it over SSH.
@Reducer
public struct SidePanelFeature {
  @ObservableState
  public struct State: Equatable {
    /// Where the panel comes from.
    public enum Source: Equatable, Sendable {
      /// A tab running Claude Code: `supacode remote panel` reads its session's
      /// snapshot. The Mac inspector and the phone's chat inspector use this.
      case claude(surfaceID: String)
      /// A pane that published the panel itself (`/side` viewer split, claude-mods
      /// sidebar 0.10.x): `supacode remote view`.
      case view(surfaceID: String)
    }

    public var source: Source
    public var title: String
    public var panel: SidePanel?
    public var error: String?
    /// Why the last tick didn't land. Kept until the next tick; polls don't clear it.
    public var humanError: String?
    public var hasLoaded = false
    /// "Your move" items being ticked or dropped right now.
    public var updatingHumans: Set<SidePanel.HumanTask.ID> = []
    /// The host can't reach the Mac right now (the phone left the foreground):
    /// polls are skipped until `resume`.
    public var isPaused = false

    public init(source: Source, title: String = "") {
      self.source = source
      self.title = title
    }

    /// A published viewer pane (the pager's side panel page).
    public init(surfaceID: String, title: String) {
      self.init(source: .view(surfaceID: surfaceID), title: title)
    }

    public var surfaceID: String {
      switch source {
      case .claude(let surfaceID), .view(let surfaceID): surfaceID
      }
    }

    /// Open "Your move" items, for a badge.
    public var pendingHumanCount: Int { panel?.openHumans.count ?? 0 }
  }

  public enum Action {
    case task
    case poll
    /// The host says when polling can't work; the panel never reads why.
    case pause
    case resume
    case response(Result<SidePanel?, any Error>)
    /// Tap or click: marks a "Your move" item done, as `/done <id>` would.
    case humanTapped(SidePanel.HumanTask.ID)
    /// Swipe or Drop: drops an item that no longer applies (`/done drop <id>`).
    case humanDropped(SidePanel.HumanTask.ID)
    case humanUpdated(SidePanel.HumanTask.ID, status: String, Result<Void, any Error>)
  }

  public enum HumanError: LocalizedError, Equatable {
    case claudeIsAsking
    case noSession

    public var errorDescription: String? {
      switch self {
      case .claudeIsAsking: "Claude is asking you something in this tab. Answer it first, then tick the item."
      case .noSession: "Claude Code isn't running in this tab, so the item can't be ticked."
      }
    }
  }

  @Dependency(\.sidePanelClient) var client
  @Dependency(\.continuousClock) var clock

  public static let pollInterval: Duration = .seconds(2)

  private enum CancelID: Hashable {
    case polling
    case poll
    case human(SidePanel.HumanTask.ID)
  }

  public init() {}

  public var body: some ReducerOf<Self> {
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

      case .pause:
        state.isPaused = true
        // The timer stays with the view's `.task`; its ticks are skipped.
        return .cancel(id: CancelID.poll)

      case .resume:
        state.isPaused = false
        return .none

      case .poll:
        guard !state.isPaused else { return .none }
        let commands = client.commands()
        let (command, emptyMeansNone) =
          switch state.source {
          case .claude(let surfaceID): (commands.panel(surfaceID: surfaceID), true)
          case .view(let surfaceID): (commands.view(surfaceID: surfaceID), false)
          }
        return .run { [client] send in
          await send(
            .response(
              Result {
                let output = try await client.run(command)
                // `remote panel` prints nothing when the tab has no snapshot yet.
                // A viewer pane always prints one, so empty there is a failed poll
                // (decode throws) and the last panel stays on screen.
                if emptyMeansNone, output.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return nil }
                return try RemoteCoding.decoder().decode(SidePanel.self, from: Data(output.utf8))
              }))
        }
        .cancellable(id: CancelID.poll, cancelInFlight: true)

      case .response(.success(let panel)):
        // Assign only on change: the Mac observes this every poll for its badge.
        if !state.hasLoaded { state.hasLoaded = true }
        if state.error != nil { state.error = nil }
        if state.panel != panel { state.panel = panel }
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
        state.humanError = nil
        // Show it right away; the next poll brings the snapshot's copy.
        if let index = state.panel?.humans?.firstIndex(where: { $0.id == id }) {
          state.panel?.humans?[index].status = status
        }
        return .send(.poll)

      case .humanUpdated(let id, _, .failure(let error)):
        state.updatingHumans.remove(id)
        state.humanError = error.localizedDescription
        return .none
      }
    }
  }

  /// Types `/done [drop] <id>` into the Claude tab, the sidebar mod's own
  /// command, so the snapshot and the agent both learn about it. Checks the
  /// tab's screen first: typed text would otherwise answer an open question or
  /// permission prompt.
  private func updateHuman(_ state: inout State, id: SidePanel.HumanTask.ID, status: String) -> Effect<Action> {
    guard !state.updatingHumans.contains(id), SidePanel.HumanTask.isTickable(id) else { return .none }
    state.updatingHumans.insert(id)
    let commands = client.commands()
    let source = state.source
    // A viewer pane shows another tab's session: find that tab from the
    // session ID the panel carries. Older panels carry none: try the pane.
    let sessionID = state.panel?.sessionId
    let text = status == "dropped" ? "/done drop \(id)" : "/done \(id)"
    return .run { [client] send in
      let result = await Result {
        var surface: String
        switch source {
        case .claude(let surfaceID):
          surface = surfaceID
        case .view(let surfaceID):
          surface = surfaceID
          if let sessionID, !sessionID.isEmpty {
            let resolved = try await client.run(commands.claudeSurface(sessionID: sessionID))
              .trimmingCharacters(in: .whitespacesAndNewlines)
            guard UUID(uuidString: resolved) != nil else { throw HumanError.noSession }
            surface = resolved
          }
        }
        let output = try await client.run(commands.claudeSession(surfaceID: surface, since: Int.max))
        let session = try RemoteCoding.decoder().decode(ClaudeSessionResponse.self, from: Data(output.utf8))
        guard session.sessionID != nil else { throw HumanError.noSession }
        guard ClaudeScreen(lines: session.screen ?? []).choices.isEmpty else { throw HumanError.claudeIsAsking }
        _ = try await client.run(commands.claudeInput(surfaceID: surface, text: text))
      }
      await send(.humanUpdated(id, status: status, result))
    }
    .cancellable(id: CancelID.human(id), cancelInFlight: true)
  }
}
