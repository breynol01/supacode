import ComposableArchitecture
import Foundation
import SupacodeFeatures
import SupacodeRemoteKit

/// Root of Supacode Remote: polls the Mac's snapshot, runs control commands
/// through the bundled CLI over SSH, and routes push taps to the tab that sent them.
@Reducer
struct RemoteAppFeature {
  enum ConnectionState: Equatable, Sendable {
    case idle
    case connecting
    case connected
    case failed(String)

    var isFailed: Bool {
      if case .failed = self { true } else { false }
    }
  }

  @ObservableState
  struct State: Equatable {
    @Shared(.hostConfig) var host
    var snapshot: RemoteSnapshot?
    var connection: ConnectionState = .idle
    var lastUpdated: Date?
    var selectedWorktreeID: String?
    var showArchived = false
    /// Local expand/collapse choices for the Mac's repository groups (true =
    /// collapsed). A group without an entry follows the Mac.
    var groupOverrides: [String: Bool] = [:]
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
    /// Snapshots that arrived without a pushed surface; two means it closed.
    var pendingOpenMisses = 0
    /// Fork (quick worktree): the repository whose one-tap worktree is being
    /// made; its "+" shows progress and ignores more taps.
    var quickCreatingRepositoryID: String?
    @Shared(.quickWorktreeEnabled) var quickWorktreeEnabled
    @Shared(.quickWorktreeStartCommand) var quickWorktreeStartCommand
    /// Reports and breadcrumbs go to the Mac once per foreground session.
    var diagnosticsShipped = false
    /// Fork (remote hardening): the last snapshot failure, classified (#103).
    var lastFailure: RemoteFailure?
    /// Snapshot failures in a row; spaces out the polls (#102).
    var consecutiveSnapshotFailures = 0
    /// Poll ticks left to skip before the next snapshot.
    var pollTicksToSkip = 0
    /// A snapshot is out: a poll tick never stacks a second one on it.
    var snapshotInFlight = false
    /// A snapshot the app cut off itself by leaving the foreground is not an
    /// outage (#144).
    var isSceneActive = true
    /// When diagnostics last went to the Mac from a failed poll (#104).
    var failureDiagnosticsShippedAt: Date?
    /// Fork (remote upload): what the Share Extension saved, until the chat
    /// it is for is on screen.
    var pendingShares: IdentifiedArrayOf<RemoteSharedItems> = []
    /// Shares already handed to a chat: a check that read the inbox just
    /// before one left it must not open it again.
    var claimedShareIDs: Set<RemoteSharedItems.ID> = []
    /// Fork (actionable pushes): answers prompts from notification buttons.
    var promptAction = PromptActionFeature.State()
    @Presents var destination: Destination.State?
    /// Fork (remote pager): the worktree's tabs, swipeable, full screen.
    @Presents var pager: WorktreePagerFeature.State?

    /// Read-only view of `host` for views: reading the `@Shared` property
    /// through a `@Bindable` store would go through its deprecated setter.
    var hostConfig: HostConfig { host }
    /// Read-only view of `quickWorktreeEnabled`, for the same reason.
    var isQuickWorktreeOn: Bool { quickWorktreeEnabled }

    /// The list as the Mac's sidebar draws it (see `RemoteSidebarLayout`).
    var sidebarSections: [RemoteSidebarSection] {
      guard let snapshot else { return [] }
      return RemoteSidebarLayout.sections(for: snapshot, showArchived: showArchived, groupOverrides: groupOverrides)
    }

    /// The full worktree behind a sidebar row, for actions and the detail view.
    func worktree(id: String) -> RemoteWorktree? {
      snapshot?.repositories.lazy.flatMap(\.worktrees).first { $0.id == id }
    }

    func repository(id: String) -> RemoteRepository? {
      snapshot?.repositories.first { $0.id == id }
    }

    var selectedWorktree: RemoteWorktree? {
      guard let selectedWorktreeID else { return nil }
      return snapshot?.repositories.lazy.flatMap(\.worktrees).first { $0.id == selectedWorktreeID }
    }

    /// When the data on screen was last fetched, while connected; nil otherwise
    /// (the root's bottom bar shows "Offline" instead).
    var freshness: Date? {
      guard case .connected = connection else { return nil }
      return lastUpdated
    }

    /// Fork (remote hardening): the Mac answered from its cache because its
    /// main thread was busy; the data dates from this time (#101).
    var busySince: Date? {
      guard case .connected = connection else { return nil }
      return snapshot?.staleSince
    }

    var attentionCount: Int {
      snapshot?.repositories.flatMap(\.worktrees).filter(\.needsAttention).count ?? 0
    }
  }

  enum PendingOpen: Equatable, Sendable {
    /// `fromPush`: a notification tap asked for it, so the activity log notes
    /// whether the tab opened.
    case surface(worktreeID: String?, surfaceID: String, fromPush: Bool = false)
    case tab(worktreeID: String, tabID: String)
    /// Fork (quick worktree): a just-created worktree's first tab.
    case firstTab(worktreeID: String)
  }

  enum Action: BindableAction {
    case binding(BindingAction<State>)
    case task
    case scenePhaseChanged(isActive: Bool)
    case refresh
    /// Fork (remote hardening): the poll timer; refreshes unless backing off.
    case pollTick
    case snapshotResponse(Result<RemoteSnapshot, any Error>)
    case selectWorktree(String?)
    case toggleGroup(name: String)
    case openTab(RemoteTab, worktreeID: String)
    case newTabTapped(worktreeID: String, input: String?)
    case sendText(worktreeID: String, tabID: String, text: String)
    case archiveTapped(RemoteWorktree)
    case unarchiveTapped(RemoteWorktree)
    case newWorktreeTapped(RemoteRepository)
    /// Fork (quick worktree): the full New Worktree sheet, from a long press.
    case newWorktreeOptionsTapped(RemoteRepository)
    /// Fork (quick worktree): the snapshot ID of the worktree "+" made.
    case quickWorktreeCreated(Result<String, any Error>)
    case settingsTapped
    /// Fork (LangGraph runs).
    case runsTapped
    /// Fork (remote voice): the microphone button, or anything that opens the voice screen.
    case voiceTapped
    case commandFinished(Result<String, any Error>)
    case pushTokenReceived(token: String, deviceName: String)
    case pushRegistered(String)
    case pushTapped(RemotePushPayload)
    /// Fork (remote widget): a widget row, or the Share Extension finishing.
    case linkOpened(URL)
    case promptAction(PromptActionFeature.Action)
    case pendingOpenExpired
    case diagnosticsShipped(Int)
    /// Fork (remote upload): look for what the Share Extension saved.
    case sharedItemsCheck
    case sharedItemsFound([RemoteSharedItems])
    case sharedItemsClaimed(RemoteSharedItems, [AttachmentSource])
    case destination(PresentationAction<Destination.Action>)
    case pager(PresentationAction<WorktreePagerFeature.Action>)

    enum Alert: Equatable {
      case confirmArchive(worktreeID: String)
    }
  }

  @Reducer
  enum Destination {
    case settings(RemoteSettingsFeature)
    case newWorktree(NewWorktreeFeature)
    /// Fork (remote voice).
    case voice(VoiceSessionFeature)
    /// Fork (LangGraph runs): reads LangSmith directly, so it works while the Mac sleeps.
    case langGraphRuns(LangGraphRunsFeature)
    case alert(AlertState<RemoteAppFeature.Action.Alert>)
  }

  @Dependency(\.remoteClient) var remoteClient
  @Dependency(\.diagnosticsShipper) var diagnosticsShipper
  @Dependency(\.shareInboxClient) var shareInboxClient
  @Dependency(\.widgetClient) var widgetClient  // Fork (remote widget)
  @Dependency(\.voiceSessionClient) var voiceSessionClient  // Fork (remote voice)
  @Dependency(\.continuousClock) var clock
  @Dependency(\.uuid) var uuid
  @Dependency(\.date.now) var now
  @Dependency(\.activityRecorder) var activityRecorder  // Fork (activity log)

  static let pollInterval: Duration = .seconds(3)
  /// Fork (remote hardening): poll ticks skipped after the Nth failure in a
  /// row, so retries come 3, 6, 12, then every 30 s (#102).
  static func backoffTicks(afterFailures failures: Int) -> Int {
    switch failures {
    case ...1: 0
    case 2: 1
    case 3: 3
    default: 9
    }
  }
  /// Diagnostics ship at most this often while polls keep failing (#104).
  static let failureDiagnosticsInterval: TimeInterval = 10 * 60
  /// How long a push tap waits for its tab before saying it's gone.
  static let pendingOpenTimeout: Duration = .seconds(15)
  static let tabClosedMessage = "That tab is no longer open on your Mac."
  static let shareMissedMessage = "The shared items missed their chat. Share them again."

  private enum CancelID {
    case polling
    case snapshot
    case pendingOpen
  }

  var body: some ReducerOf<Self> {
    BindingReducer()
    Scope(state: \.promptAction, action: \.promptAction) { PromptActionFeature() }
    Reduce { state, action in
      switch action {
      case .binding:
        return .none

      case .toggleGroup(let name):
        let isCollapsed = state.sidebarSections.contains {
          if case .group(name, true, _) = $0.kind { true } else { false }
        }
        state.groupOverrides[name] = !isCollapsed
        return .none

      case .task:
        guard state.host.isComplete else {
          state.destination = .settings(RemoteSettingsFeature.State())
          return .none
        }
        return .merge(startPolling(&state), checkSharedItems())

      case .scenePhaseChanged(let isActive):
        guard isActive else {
          // iOS suspends sockets in the background; stop polling and drop the
          // connection so the next foreground reconnects cleanly. An open chat
          // or panel stops first, and nothing may redial until the app is back:
          // their next poll used to reopen the connection just closed (#150).
          // A cancelled snapshot may never answer, and a poll tick waits on
          // `snapshotInFlight` (#144).
          state.isSceneActive = false
          state.snapshotInFlight = false
          remoteClient.setDialsSuspended(true)
          return .merge(
            .cancel(id: CancelID.polling),
            .cancel(id: CancelID.snapshot),
            .concatenate(
              sendToLivePage(state, chat: .pause, sidePanel: .pause),
              .run { [remoteClient, voiceSessionClient] _ in
                // Fork (remote voice): a session being started closes it when done.
                guard !voiceSessionClient.isStarting() else { return }
                await remoteClient.disconnect()
              }
            )
          )
        }
        remoteClient.setDialsSuspended(false)
        guard !state.isSceneActive else { return .none }
        state.isSceneActive = true
        state.diagnosticsShipped = false
        state.pollTicksToSkip = 0
        return .merge(
          state.host.isComplete ? .merge(startPolling(&state), checkSharedItems()) : .none,
          sendToLivePage(state, chat: .resume, sidePanel: .resume)
        )

      case .refresh:
        guard state.host.isComplete else { return .none }
        // Keep a failure on screen while retrying; flipping back to "connecting"
        // every poll hid why it failed behind an endless spinner.
        if state.snapshot == nil, state.connection == .idle { state.connection = .connecting }
        state.snapshotInFlight = true
        let host = state.host
        return .run { send in
          await send(.snapshotResponse(Result { try await remoteClient.snapshot(host) }))
        }
        .cancellable(id: CancelID.snapshot, cancelInFlight: true)

      case .pollTick:
        guard state.host.isComplete, !state.snapshotInFlight else { return .none }
        guard state.pollTicksToSkip == 0 else {
          state.pollTicksToSkip -= 1
          return .none
        }
        return .send(.refresh)

      case .snapshotResponse(.success(let snapshot)):
        state.snapshotInFlight = false
        state.consecutiveSnapshotFailures = 0
        state.pollTicksToSkip = 0
        state.lastFailure = nil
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
        if let pagerID = state.pager?.worktreeID {
          let worktree = state.worktree(id: pagerID)
          state.pager?.update(tabs: worktree?.tabs ?? [], worktreeName: worktree?.name)
        }
        let resolved = resolvePendingOpen(&state)
        let targets = RemoteShareTarget.targets(in: snapshot)
        let awaiting = Set(
          snapshot.repositories.flatMap(\.worktrees).flatMap(\.tabs)
            .filter { tab in tab.agents.contains { $0.activity == .awaitingInput } }
            .map(\.surfaceID))
        return .merge(
          resolved, registerPushIfNeeded(state), shipDiagnosticsIfNeeded(&state),
          .send(.promptAction(.awaitingSurfacesChanged(awaiting))),
          .run { [shareInboxClient] _ in await shareInboxClient.saveTargets(targets) },
          .run { [widgetClient] _ in await widgetClient.save(WidgetSummary(snapshot: snapshot)) },
          .run { [voiceSessionClient] _ in await voiceSessionClient.saveProjects(RemoteProject.projects(in: snapshot)) }
        )

      case .snapshotResponse(.failure(let error)):
        state.snapshotInFlight = false
        guard state.isSceneActive else { return .none }
        let failure = RemoteFailure(error)
        let isFirstOfLaunch = state.snapshot == nil && state.consecutiveSnapshotFailures == 0
        state.consecutiveSnapshotFailures += 1
        state.pollTicksToSkip = Self.backoffTicks(afterFailures: state.consecutiveSnapshotFailures)
        if failure == .channelFailed, isFirstOfLaunch {
          // The first exec on a fresh session can lose its channel (#115): ask
          // again now, once. A second failure backs off like any other.
          DiagnosticsStore.log(
            "app", "first snapshot failed (\(failure.kind)), retrying now: \(String(reflecting: error))",
            level: .warning)
          return .send(.refresh)
        }
        if state.lastFailure != failure {
          // `String(reflecting:)`: NIOSSH's errors are structs whose
          // `localizedDescription` is only "NIOSSHError error 1".
          DiagnosticsStore.log(
            "app", "snapshot failed (\(failure.kind)): \(String(reflecting: error))", level: .warning)
        }
        state.lastFailure = failure
        state.connection = .failed(failure.message)
        return shipDiagnosticsAfterFailure(&state, failure)

      case .diagnosticsShipped(let count):
        if count > 0 { DiagnosticsStore.log("diagnostics", "sent \(count) file(s) to the Mac") }
        return .none

      case .sharedItemsCheck:
        return checkSharedItems()

      case .sharedItemsFound(let shares):
        // A share already waiting here keeps waiting; only a new one moves the screen.
        let fresh = shares.filter {
          state.pendingShares[id: $0.id] == nil && !state.claimedShareIDs.contains($0.id)
        }
        guard let newest = fresh.last else { return .none }
        state.pendingShares.append(contentsOf: fresh)
        state.selectedWorktreeID = newest.worktreeID
        state.pendingOpen = .surface(worktreeID: newest.worktreeID, surfaceID: newest.surfaceID)
        state.pendingOpenAsChat = true
        state.pendingOpenMisses = 0
        if resolveIfPresent(&state) { return .merge(.cancel(id: CancelID.pendingOpen), .send(.refresh)) }
        return .merge(.send(.refresh), expirePendingOpen())

      case .sharedItemsClaimed(let share, let sources):
        guard let chat = state.pager?.live?.chat,
          chat.surfaceID.caseInsensitiveCompare(share.surfaceID) == .orderedSame
        else {
          state.banner = Self.shareMissedMessage
          return .none
        }
        let received = ClaudeChatFeature.Action.sharedItemsReceived(text: share.text, sources: sources)
        return .send(.pager(.presented(.live(.presented(.chat(received))))))

      case .selectWorktree(let id):
        state.selectedWorktreeID = id
        // One Claude Code tab: that's where a tap means to go.
        if let id, let worktree = state.worktree(id: id) {
          let claudeTabs = worktree.tabs.filter(\.runsClaude)
          if claudeTabs.count == 1 { present(claudeTabs[0], in: worktree, &state) }
        }
        return .none

      case .openTab(let tab, let worktreeID):
        guard tab.kind == .terminal else {
          state.banner = "Browser tabs can't be opened remotely."
          return .none
        }
        if let worktree = state.worktree(id: worktreeID) {
          present(tab, in: worktree, &state)
        } else {
          present(tab, worktreeID: worktreeID, name: tab.title, tabs: [tab], &state)
        }
        return .none

      case .newTabTapped(let worktreeID, let input):
        let tabID = uuid().uuidString
        state.pendingOpen = .tab(worktreeID: worktreeID, tabID: tabID)
        state.pendingOpenAsChat = input.map(Self.runsClaude) ?? false
        return runCommand(&state, state.host.commands.newTab(worktreeID: worktreeID, input: input, tabID: tabID))

      case .sendText(let worktreeID, let tabID, let text):
        guard !text.isEmpty else { return .none }
        activityRecorder("terminal_send")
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
        activityRecorder("worktree_archive")
        if state.selectedWorktreeID == worktreeID { state.selectedWorktreeID = nil }
        return runCommand(&state, state.host.commands.archiveWorktree(worktreeID: worktreeID))

      case .unarchiveTapped(let worktree):
        // Non-destructive, so no confirmation: matches the Mac sidebar's one-click Unarchive.
        return runCommand(&state, state.host.commands.unarchiveWorktree(worktreeID: worktree.id))

      case .newWorktreeTapped(let repository):
        guard state.quickWorktreeEnabled else { return .send(.newWorktreeOptionsTapped(repository)) }
        guard state.quickCreatingRepositoryID == nil else { return .none }
        state.quickCreatingRepositoryID = repository.id
        return quickCreateWorktree(in: repository, state)

      case .newWorktreeOptionsTapped(let repository):
        state.destination = .newWorktree(
          NewWorktreeFeature.State(repositoryID: repository.id, repositoryName: repository.name))
        return .none

      case .quickWorktreeCreated(.success(let worktreeID)):
        state.quickCreatingRepositoryID = nil
        return open(newWorktree: worktreeID, asChat: Self.runsClaude(state.quickWorktreeStartCommand), &state)

      case .quickWorktreeCreated(.failure(let error)):
        state.quickCreatingRepositoryID = nil
        state.banner = error.localizedDescription
        return .send(.refresh)

      case .settingsTapped:
        state.destination = .settings(RemoteSettingsFeature.State())
        return .none

      case .runsTapped:
        state.destination = .langGraphRuns(LangGraphRunsFeature.State())
        return .none

      case .voiceTapped:
        guard state.host.isComplete else { return .none }  // Settings is already asking for it.
        if case .voice = state.destination { return .none }  // Don't throw away what was said.
        state.pager = nil
        state.destination = .voice(
          VoiceSessionFeature.State(projects: state.snapshot.map(RemoteProject.projects(in:)) ?? []))
        return .none

      case .destination(.presented(.voice(.delegate(.started(let worktreeID))))):
        state.destination = nil
        return open(newWorktree: worktreeID, asChat: true, &state)

      case .commandFinished(.success):
        state.actionInFlight = false
        return .send(.refresh)

      case .commandFinished(.failure(let error)):
        activityRecorder("command", outcome: .failed, message: error.localizedDescription)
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
        var tapAttributes = ["kind": payload.surfaceID == nil ? "worktree" : "tab"]
        if let surfaceID = payload.surfaceID { tapAttributes["surface"] = ActivityEvent.shortID(surfaceID) }
        activityRecorder("push_tapped", attributes: tapAttributes)
        if let worktreeID = payload.worktreeID { state.selectedWorktreeID = worktreeID }
        guard let surfaceID = payload.surfaceID else { return .send(.refresh) }
        state.pendingOpen = .surface(worktreeID: payload.worktreeID, surfaceID: surfaceID, fromPush: true)
        state.pendingOpenMisses = 0
        // A tap from the lock screen arrives before the first snapshot: it
        // resolves (or expires) as fresh snapshots come in.
        if resolveIfPresent(&state) { return .merge(.cancel(id: CancelID.pendingOpen), .send(.refresh)) }
        return .merge(.send(.refresh), expirePendingOpen())

      case .linkOpened(let url):
        switch RemoteDeepLink(url: url) {
        case .open(let worktreeID, let surfaceID?):
          return .send(
            .pushTapped(RemotePushPayload(kind: .notification, worktreeID: worktreeID, surfaceID: surfaceID)))
        case .open(let worktreeID, nil):
          state.pager = nil
          return .concatenate(.send(.selectWorktree(worktreeID)), .send(.refresh))
        case .list:
          state.pager = nil
          state.selectedWorktreeID = nil
          return .none
        case .voice:
          return .send(.voiceTapped)
        case .share, nil:
          return checkSharedItems()
        }

      case .pendingOpenExpired:
        guard let pending = state.pendingOpen else { return .none }
        recordFailedOpen(pending)
        state.pendingOpen = nil
        state.pendingOpenAsChat = false
        state.banner = Self.tabClosedMessage
        return .none

      case .destination(.presented(.newWorktree(.delegate(.created(let worktreeID))))):
        state.destination = nil
        state.selectedWorktreeID = worktreeID
        return .send(.refresh)

      case .destination(.presented(.settings(.delegate(.hostChanged)))):
        state.snapshot = nil
        state.registeredPushToken = nil
        state.connection = .idle
        let host = state.host
        return .merge(
          .run { _ in await remoteClient.disconnect() },
          .run { [widgetClient] _ in await widgetClient.hostChanged(host) },
          startPolling(&state)
        )

      case .destination:
        return .none

      case .pager(.dismiss):
        // Leaving a tab: refresh so badges reflect what happened there.
        return .send(.refresh)

      case .pager, .promptAction:
        return .none
      }
    }
    .ifLet(\.$destination, action: \.destination)
    .ifLet(\.$pager, action: \.pager) { WorktreePagerFeature() }
    // Fork (remote upload): after any action (a push tap, a swipe), hand a
    // waiting share to its chat once that chat is the live page.
    Reduce { state, _ in
      guard !state.pendingShares.isEmpty, let chat = state.pager?.live?.chat,
        let share = state.pendingShares.first(where: {
          $0.surfaceID.caseInsensitiveCompare(chat.surfaceID) == .orderedSame
        })
      else { return .none }
      state.pendingShares.remove(id: share.id)
      state.claimedShareIDs.insert(share.id)
      return .run { [shareInboxClient] send in
        let sources = await shareInboxClient.claim(share)
        await send(.sharedItemsClaimed(share, sources))
      }
    }
  }

  // MARK: Helpers.

  private func startPolling(_ state: inout State) -> Effect<Action> {
    .run { [clock] send in
      await send(.refresh)
      for await _ in clock.timer(interval: Self.pollInterval) {
        await send(.pollTick)
      }
    }
    .cancellable(id: CancelID.polling, cancelInFlight: true)
  }

  /// The pager's live page: the only chat or panel talking to the Mac.
  private func sendToLivePage(
    _ state: State, chat: ClaudeChatFeature.Action, sidePanel: SidePanelFeature.Action
  ) -> Effect<Action> {
    switch state.pager?.live {
    case .chat?: .send(.pager(.presented(.live(.presented(.chat(chat))))))
    case .sidePanel?: .send(.pager(.presented(.live(.presented(.sidePanel(sidePanel))))))
    case nil: .none
    }
  }

  private func checkSharedItems() -> Effect<Action> {
    .run { [shareInboxClient] send in
      let shares = await shareInboxClient.pending()
      if !shares.isEmpty { await send(.sharedItemsFound(shares)) }
    }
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

  /// Fork (remote hardening): a failed poll that still reached the Mac over SSH
  /// ships diagnostics anyway: the upload writes files and never needs the app,
  /// so it works while the app is the thing failing (#104).
  private func shipDiagnosticsAfterFailure(_ state: inout State, _ failure: RemoteFailure) -> Effect<Action> {
    guard failure.reachedMac else { return .none }
    let now = now
    if let last = state.failureDiagnosticsShippedAt,
      now.timeIntervalSince(last) < Self.failureDiagnosticsInterval
    {
      return .none
    }
    state.failureDiagnosticsShippedAt = now
    DiagnosticsStore.log("diagnostics", "shipping after a failed poll (\(failure.kind))")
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

  /// A command that starts Claude Code opens as chat, not a terminal.
  static func runsClaude(_ command: String) -> Bool { SessionLauncher.runsClaude(command) }

  /// Fork (quick worktree): `repo worktree-new --random` (never the Mac's
  /// branch-name prompt), then the start command typed into its first tab.
  /// That tab already exists when the CLI returns, and typing there (rather
  /// than a new tab) runs it after the setup script with no empty shell beside it.
  private func quickCreateWorktree(in repository: RemoteRepository, _ state: State) -> Effect<Action> {
    let host = state.host
    let launcher = SessionLauncher(run: remoteClient.run)
    let request = SessionLauncher.Request(repositoryID: repository.id, startCommand: state.quickWorktreeStartCommand)
    return .run { [activityRecorder] send in
      let started = ContinuousClock.now
      let result = await Result { try await launcher.launch(request, on: host) }
      // Fork (activity log): how long "+" took, start command included.
      switch result {
      case .success:
        activityRecorder("quick_worktree", outcome: .ok, duration: started.duration(to: .now))
      case .failure(let error):
        activityRecorder(
          "quick_worktree", outcome: .failed, duration: started.duration(to: .now), message: error.localizedDescription)
      }
      await send(.quickWorktreeCreated(result))
    }
  }

  /// Opens a worktree just made on the Mac at its first tab, once a snapshot has it.
  private func open(newWorktree worktreeID: String, asChat: Bool, _ state: inout State) -> Effect<Action> {
    state.selectedWorktreeID = worktreeID
    state.pendingOpen = .firstTab(worktreeID: worktreeID)
    state.pendingOpenAsChat = asChat
    state.pendingOpenMisses = 0
    return .merge(.send(.refresh), expirePendingOpen())
  }

  private func expirePendingOpen() -> Effect<Action> {
    .run { [clock] send in
      try await clock.sleep(for: Self.pendingOpenTimeout)
      await send(.pendingOpenExpired)
    }
    .cancellable(id: CancelID.pendingOpen, cancelInFlight: true)
  }

  /// After a snapshot: opens a pending tab once it appears, or gives up on a
  /// pushed surface after two snapshots without it.
  private func resolvePendingOpen(_ state: inout State) -> Effect<Action> {
    guard let pending = state.pendingOpen else { return .none }
    if resolveIfPresent(&state) { return .cancel(id: CancelID.pendingOpen) }
    guard case .surface = pending else { return .none }
    state.pendingOpenMisses += 1
    guard state.pendingOpenMisses >= 2 else { return .none }
    recordFailedOpen(pending)
    state.pendingOpen = nil
    state.banner = Self.tabClosedMessage
    return .cancel(id: CancelID.pendingOpen)
  }

  /// Fork (activity log): a pending open that never found its tab.
  private func recordFailedOpen(_ pending: PendingOpen) {
    var attributes: [String: String] = [:]
    if case .surface(_, let surfaceID, _) = pending { attributes["surface"] = ActivityEvent.shortID(surfaceID) }
    activityRecorder("open_tab", outcome: .failed, message: Self.tabClosedMessage, attributes: attributes)
  }

  /// Opens the pending tab if the current snapshot has it.
  @discardableResult
  private func resolveIfPresent(_ state: inout State) -> Bool {
    guard let pending = state.pendingOpen, let snapshot = state.snapshot else { return false }
    let worktrees = snapshot.repositories.flatMap(\.worktrees)
    let match: (RemoteWorktree, RemoteTab)? =
      switch pending {
      case .surface(_, let surfaceID, _):
        worktrees.lazy.compactMap { worktree in
          worktree.tabs.first { $0.surfaceID.caseInsensitiveCompare(surfaceID) == .orderedSame }
            .map { (worktree, $0) }
        }.first
      case .tab(let worktreeID, let tabID):
        worktrees.first { $0.id == worktreeID }.flatMap { worktree in
          worktree.tabs.first { $0.id.caseInsensitiveCompare(tabID) == .orderedSame }.map { (worktree, $0) }
        }
      case .firstTab(let worktreeID):
        worktrees.first { $0.id == worktreeID }.flatMap { worktree in
          worktree.tabs.first { $0.kind == .terminal }.map { (worktree, $0) }
        }
      }
    guard let (worktree, tab) = match else { return false }
    // Fork (activity log): the tap's tab opened; a tap without this led nowhere.
    if case .surface(_, let surfaceID, true) = pending {
      activityRecorder("open_tab", outcome: .ok, attributes: ["surface": ActivityEvent.shortID(surfaceID)])
    }
    state.pendingOpen = nil
    state.pendingOpenMisses = 0
    state.selectedWorktreeID = worktree.id
    present(tab, in: worktree, &state)
    return true
  }

  private func present(_ tab: RemoteTab, in worktree: RemoteWorktree, _ state: inout State) {
    present(tab, worktreeID: worktree.id, name: worktree.name, tabs: worktree.tabs, &state)
  }

  /// Opens the pager on `tab`: re-targets one already showing that worktree,
  /// or replaces whatever is on screen (one full-screen cover at a time).
  private func present(_ tab: RemoteTab, worktreeID: String, name: String, tabs: [RemoteTab], _ state: inout State) {
    let forceChat = state.pendingOpenAsChat
    state.pendingOpenAsChat = false
    if state.pager?.worktreeID == worktreeID {
      state.pager?.update(tabs: tabs, worktreeName: name)
      if forceChat {
        state.pager?.modeOverrides[tab.surfaceID] = .chat
        state.pager?.focusComposerSurface = tab.surfaceID
      }
      state.pager?.select(tab.surfaceID)
      state.pager?.refreshLive()
      return
    }
    state.pager = WorktreePagerFeature.State(
      worktreeID: worktreeID, worktreeName: name, pages: tabs, selection: tab.surfaceID, forceChat: forceChat)
  }
}

extension RemoteAppFeature.Destination.State: Equatable {}
