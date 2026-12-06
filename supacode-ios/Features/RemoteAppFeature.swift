import ComposableArchitecture
import Foundation
import SupacodeRemoteKit

/// Root of Supacode Remote: polls the Mac's snapshot, runs control commands
/// through the bundled CLI over SSH, and routes push taps to a terminal.
@Reducer
struct RemoteAppFeature {
  /// The tab a full-screen terminal is attached to.
  struct TerminalTarget: Equatable, Identifiable, Sendable {
    var surfaceID: String
    var title: String
    var id: String { surfaceID }
  }

  /// A row hoisted into the Pinned or Active section; keeps its repository
  /// name for the caption.
  struct HoistedWorktree: Equatable, Identifiable, Sendable {
    var repositoryName: String
    var worktree: RemoteWorktree
    var id: String { worktree.id }
  }

  enum ConnectionState: Equatable, Sendable {
    case idle
    case connecting
    case connected
    case failed(String)
  }

  @ObservableState
  struct State: Equatable {
    @Shared(.hostConfig) var host
    var snapshot: RemoteSnapshot?
    var connection: ConnectionState = .idle
    var lastUpdated: Date?
    var selectedWorktreeID: String?
    var showArchived = false
    var terminal: TerminalTarget?
    var actionInFlight = false
    var banner: String?
    var pushToken: String?
    /// Shown next to the token in the Mac's Settings → Remote Access.
    var deviceName = "iOS device"
    /// Token last registered with the Mac, so polls don't re-register.
    var registeredPushToken: String?
    /// A push tap or "new tab" waiting for its surface to show up in a snapshot.
    var pendingOpen: PendingOpen?
    /// The pending new tab runs Claude Code: open it as chat, not a terminal.
    var pendingOpenAsChat = false
    /// Reports and breadcrumbs go to the Mac once per foreground session.
    var diagnosticsShipped = false
    @Presents var destination: Destination.State?
    /// Native view of a tab running Claude Code (instead of its terminal).
    @Presents var chat: ClaudeChatFeature.State?

    /// Read-only view of `host` for views: reading the `@Shared` property
    /// through a `@Bindable` store would go through its deprecated setter.
    var hostConfig: HostConfig { host }

    /// Repository sections, minus worktrees hoisted into `pinnedWorktrees`
    /// and `activeWorktrees`.
    var visibleRepositories: [RemoteRepository] {
      guard let snapshot else { return [] }
      return snapshot.repositories.map { repository in
        var repository = repository
        repository.worktrees = repository.worktrees.filter {
          $0.status != .pinned && !$0.isActive && (showArchived || $0.status != .archived)
        }
        return repository
      }
    }

    /// The Pinned section, above Active as on the Mac sidebar: across
    /// repositories, by name. A pinned worktree stays here even while active.
    var pinnedWorktrees: [HoistedWorktree] {
      hoisted { $0.status == .pinned ? 0 : nil }
    }

    /// The Active section, as on the Mac sidebar: across repositories, most
    /// urgent first, then by name.
    var activeWorktrees: [HoistedWorktree] {
      hoisted { $0.status == .pinned ? nil : $0.activityRank }
    }

    /// Worktrees `rank` keeps, lowest rank first, then by name.
    private func hoisted(rank: (RemoteWorktree) -> Int?) -> [HoistedWorktree] {
      guard let snapshot else { return [] }
      return snapshot.repositories
        .flatMap { repository in
          repository.worktrees.compactMap { worktree in
            rank(worktree).map { (rank: $0, row: HoistedWorktree(repositoryName: repository.name, worktree: worktree)) }
          }
        }
        .sorted {
          ($0.rank, $0.row.worktree.name.lowercased(), $0.row.worktree.id)
            < ($1.rank, $1.row.worktree.name.lowercased(), $1.row.worktree.id)
        }
        .map(\.row)
    }

    var selectedWorktree: RemoteWorktree? {
      guard let selectedWorktreeID else { return nil }
      return snapshot?.repositories.lazy.flatMap(\.worktrees).first { $0.id == selectedWorktreeID }
    }

    var attentionCount: Int {
      snapshot?.repositories.flatMap(\.worktrees).filter(\.needsAttention).count ?? 0
    }
  }

  enum PendingOpen: Equatable, Sendable {
    case surface(worktreeID: String?, surfaceID: String)
    case tab(worktreeID: String, tabID: String)
  }

  enum Action: BindableAction {
    case binding(BindingAction<State>)
    case task
    case scenePhaseChanged(isActive: Bool)
    case refresh
    case snapshotResponse(Result<RemoteSnapshot, any Error>)
    case selectWorktree(String?)
    case openTab(RemoteTab)
    case setTerminal(TerminalTarget?)
    case newTabTapped(worktreeID: String, input: String?)
    case sendText(worktreeID: String, tabID: String, text: String)
    case archiveTapped(RemoteWorktree)
    case unarchiveTapped(RemoteWorktree)
    case newWorktreeTapped(RemoteRepository)
    case settingsTapped
    case commandFinished(Result<String, any Error>)
    case pushTokenReceived(token: String, deviceName: String)
    case pushRegistered(String)
    case pushTapped(RemotePushPayload)
    case diagnosticsShipped(Int)
    case destination(PresentationAction<Destination.Action>)
    case chat(PresentationAction<ClaudeChatFeature.Action>)

    enum Alert: Equatable {
      case confirmArchive(worktreeID: String)
    }
  }

  @Reducer
  enum Destination {
    case settings(RemoteSettingsFeature)
    case newWorktree(NewWorktreeFeature)
    case alert(AlertState<RemoteAppFeature.Action.Alert>)
  }

  @Dependency(\.remoteClient) var remoteClient
  @Dependency(\.diagnosticsShipper) var diagnosticsShipper
  @Dependency(\.continuousClock) var clock
  @Dependency(\.uuid) var uuid

  static let pollInterval: Duration = .seconds(3)

  private enum CancelID {
    case polling
    case snapshot
  }

  var body: some ReducerOf<Self> {
    BindingReducer()
    Reduce { state, action in
      switch action {
      case .binding:
        return .none

      case .task:
        guard state.host.isComplete else {
          state.destination = .settings(RemoteSettingsFeature.State())
          return .none
        }
        return startPolling(&state)

      case .scenePhaseChanged(let isActive):
        guard isActive else {
          // iOS suspends sockets in the background; stop polling and drop the
          // connection so the next foreground reconnects cleanly.
          return .merge(
            .cancel(id: CancelID.polling),
            .run { _ in await remoteClient.disconnect() }
          )
        }
        state.diagnosticsShipped = false
        return state.host.isComplete ? startPolling(&state) : .none

      case .refresh:
        guard state.host.isComplete else { return .none }
        // Keep a failure on screen while retrying; flipping back to "connecting"
        // every poll hid why it failed behind an endless spinner.
        if state.snapshot == nil, state.connection == .idle { state.connection = .connecting }
        let host = state.host
        return .run { send in
          await send(.snapshotResponse(Result { try await remoteClient.snapshot(host) }))
        }
        .cancellable(id: CancelID.snapshot, cancelInFlight: true)

      case .snapshotResponse(.success(let snapshot)):
        if state.connection != .connected {
          DiagnosticsStore.log("app", "connected to \(snapshot.hostName) (protocol \(snapshot.protocolVersion))")
        }
        state.snapshot = snapshot
        state.connection = .connected
        state.lastUpdated = snapshot.generatedAt
        if state.selectedWorktreeID != nil, state.selectedWorktree == nil {
          // Archived or deleted on the Mac since the last poll.
          state.selectedWorktreeID = nil
        }
        resolvePendingOpen(&state)
        return .merge(registerPushIfNeeded(state), shipDiagnosticsIfNeeded(&state))

      case .snapshotResponse(.failure(let error)):
        let message = error.localizedDescription
        if state.connection != .failed(message) {
          DiagnosticsStore.log("app", "snapshot failed: \(message)")
        }
        state.connection = .failed(message)
        return .none

      case .diagnosticsShipped(let count):
        if count > 0 { DiagnosticsStore.log("diagnostics", "sent \(count) file(s) to the Mac") }
        return .none

      case .selectWorktree(let id):
        state.selectedWorktreeID = id
        return .none

      case .openTab(let tab):
        guard tab.kind == .terminal else {
          state.banner = "Browser tabs can't be opened remotely."
          return .none
        }
        present(tab, in: &state)
        return .none

      case .setTerminal(let target):
        state.terminal = target
        // Leaving a terminal: refresh so badges reflect what happened there.
        return target == nil ? .send(.refresh) : .none

      case .newTabTapped(let worktreeID, let input):
        let tabID = uuid().uuidString
        state.pendingOpen = .tab(worktreeID: worktreeID, tabID: tabID)
        state.pendingOpenAsChat = input?.trimmingCharacters(in: .whitespaces).hasPrefix("claude") ?? false
        return runCommand(&state, state.host.commands.newTab(worktreeID: worktreeID, input: input, tabID: tabID))

      case .sendText(let worktreeID, let tabID, let text):
        guard !text.isEmpty else { return .none }
        return runCommand(&state, state.host.commands.sendText(worktreeID: worktreeID, tabID: tabID, text: text))

      case .archiveTapped(let worktree):
        state.destination = .alert(
          AlertState {
            TextState("Archive \(worktree.name)?")
          } actions: {
            ButtonState(role: .destructive, action: .confirmArchive(worktreeID: worktree.id)) {
              TextState("Archive")
            }
            ButtonState(role: .cancel) { TextState("Cancel") }
          } message: {
            TextState("The worktree moves to Archived on the Mac. Its files stay on disk.")
          }
        )
        return .none

      case .destination(.presented(.alert(.confirmArchive(let worktreeID)))):
        if state.selectedWorktreeID == worktreeID { state.selectedWorktreeID = nil }
        return runCommand(&state, state.host.commands.archiveWorktree(worktreeID: worktreeID))

      case .unarchiveTapped(let worktree):
        // Non-destructive, so no confirmation: matches the Mac sidebar's one-click Unarchive.
        return runCommand(&state, state.host.commands.unarchiveWorktree(worktreeID: worktree.id))

      case .newWorktreeTapped(let repository):
        state.destination = .newWorktree(
          NewWorktreeFeature.State(repositoryID: repository.id, repositoryName: repository.name))
        return .none

      case .settingsTapped:
        state.destination = .settings(RemoteSettingsFeature.State())
        return .none

      case .commandFinished(.success):
        state.actionInFlight = false
        return .send(.refresh)

      case .commandFinished(.failure(let error)):
        state.actionInFlight = false
        state.pendingOpen = nil
        state.banner = error.localizedDescription
        return .send(.refresh)

      case .pushTokenReceived(let token, let deviceName):
        state.pushToken = token
        state.deviceName = deviceName
        return registerPushIfNeeded(state)

      case .pushRegistered(let token):
        state.registeredPushToken = token
        return .none

      case .pushTapped(let payload):
        if let worktreeID = payload.worktreeID { state.selectedWorktreeID = worktreeID }
        if let surfaceID = payload.surfaceID {
          state.pendingOpen = .surface(worktreeID: payload.worktreeID, surfaceID: surfaceID)
          resolvePendingOpen(&state)
        }
        return .send(.refresh)

      case .destination(.presented(.newWorktree(.delegate(.created(let worktreeID))))):
        state.destination = nil
        state.selectedWorktreeID = worktreeID
        return .send(.refresh)

      case .destination(.presented(.settings(.delegate(.hostChanged)))):
        state.snapshot = nil
        state.registeredPushToken = nil
        state.connection = .idle
        return .merge(
          .run { _ in await remoteClient.disconnect() },
          startPolling(&state)
        )

      case .destination:
        return .none

      case .chat(.presented(.delegate(.openTerminal(let surfaceID, let title)))):
        state.chat = nil
        let target = TerminalTarget(surfaceID: surfaceID, title: title)
        return .run { [clock] send in
          // One full-screen cover at a time: let the chat finish dismissing.
          try await clock.sleep(for: .milliseconds(500))
          await send(.setTerminal(target))
        }

      case .chat(.dismiss):
        return .send(.refresh)

      case .chat:
        return .none
      }
    }
    .ifLet(\.$destination, action: \.destination)
    .ifLet(\.$chat, action: \.chat) { ClaudeChatFeature() }
  }

  // MARK: Helpers.

  private func startPolling(_ state: inout State) -> Effect<Action> {
    .run { [clock] send in
      await send(.refresh)
      for await _ in clock.timer(interval: Self.pollInterval) {
        await send(.refresh)
      }
    }
    .cancellable(id: CancelID.polling, cancelInFlight: true)
  }

  private func runCommand(_ state: inout State, _ command: String) -> Effect<Action> {
    state.actionInFlight = true
    state.banner = nil
    let host = state.host
    return .run { send in
      await send(.commandFinished(Result { try await remoteClient.run(command, host) }))
    }
  }

  private func shipDiagnosticsIfNeeded(_ state: inout State) -> Effect<Action> {
    guard !state.diagnosticsShipped else { return .none }
    state.diagnosticsShipped = true
    let host = state.host
    return .run { [diagnosticsShipper, remoteClient] send in
      let count = await diagnosticsShipper.ship(device: UIDeviceInfo.folderName, commands: host.commands) {
        _ = try await remoteClient.run($0, host)
      }
      await send(.diagnosticsShipped(count))
    }
  }

  private func registerPushIfNeeded(_ state: State) -> Effect<Action> {
    guard state.connection == .connected,
      let token = state.pushToken,
      token != state.registeredPushToken
    else { return .none }
    let host = state.host
    let command = host.commands.registerDevice(
      token: token,
      environment: PushEnvironment.current,
      name: state.deviceName
    )
    return .run { send in
      // Best effort: a failure retries on the next successful poll.
      if (try? await remoteClient.run(command, host)) != nil {
        await send(.pushRegistered(token))
      }
    }
  }

  /// Opens a pending terminal once its surface appears in the snapshot.
  private func resolvePendingOpen(_ state: inout State) {
    guard let pending = state.pendingOpen, let snapshot = state.snapshot else { return }
    let worktrees = snapshot.repositories.flatMap(\.worktrees)
    let match: (RemoteWorktree, RemoteTab)? =
      switch pending {
      case .surface(_, let surfaceID):
        worktrees.lazy.compactMap { worktree in
          worktree.tabs.first { $0.surfaceID.caseInsensitiveCompare(surfaceID) == .orderedSame }
            .map { (worktree, $0) }
        }.first
      case .tab(let worktreeID, let tabID):
        worktrees.first { $0.id == worktreeID }.flatMap { worktree in
          worktree.tabs.first { $0.id.caseInsensitiveCompare(tabID) == .orderedSame }.map { (worktree, $0) }
        }
      }
    guard let (worktree, tab) = match else { return }
    state.pendingOpen = nil
    state.selectedWorktreeID = worktree.id
    present(tab, in: &state)
  }

  /// Claude Code tabs open as chat; everything else as a terminal.
  private func present(_ tab: RemoteTab, in state: inout State) {
    let isClaude = state.pendingOpenAsChat || tab.agents.contains { $0.agent == "claude" }
    state.pendingOpenAsChat = false
    if isClaude {
      state.chat = ClaudeChatFeature.State(surfaceID: tab.surfaceID, tabTitle: tab.title)
    } else {
      state.terminal = TerminalTarget(surfaceID: tab.surfaceID, title: tab.title)
    }
  }
}

extension RemoteAppFeature.Destination.State: Equatable {}
