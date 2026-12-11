import ComposableArchitecture
import Foundation
import SupacodeRemoteKit
import SupacodeSettingsShared

/// Fork (remote companion): forwards agent presence changes and terminal
/// notifications to `RemotePushClient`, which decides whether to push to the
/// iOS companion. Kept out of `AppFeature.swift` so the upstream file carries
/// only the two call sites.
extension AppFeature {
  func remotePushPresenceEffect(surfaces: Set<UUID>, state: State) -> Effect<Action> {
    let updates = Self.remotePushUpdates(surfaces: surfaces, state: state)
    guard !updates.isEmpty else { return .none }
    @Dependency(RemotePushClient.self) var remotePushClient
    return .run { _ in
      await remotePushClient.presenceChanged(updates)
    }
  }

  func remotePushNotificationEffect(
    worktreeID: Worktree.ID,
    surfaceID: UUID,
    title: String,
    body: String,
    state: State
  ) -> Effect<Action> {
    @Dependency(RemotePushClient.self) var remotePushClient
    let notification = RemotePushClient.TerminalNotification(
      surfaceID: surfaceID,
      title: title,
      body: body,
      worktreeID: WorktreeStatusQueryResponse.encoded(id: worktreeID.rawValue),
      worktreeName: state.repositories.worktree(for: worktreeID)?.name
    )
    return .run { _ in
      await remotePushClient.terminalNotification(notification)
    }
  }

  /// Resolves each changed surface to its headline activity and display names.
  /// Surfaces not attached to a sidebar row (closed tabs) still report, with
  /// nil names, so the tracker can forget them.
  static func remotePushUpdates(surfaces: Set<UUID>, state: State) -> [RemotePushClient.SurfaceUpdate] {
    let presence = state.agentPresence
    let surfaceToItemID = state.repositories.surfaceToItemID
    return surfaces.sorted { $0.uuidString < $1.uuidString }.map { surfaceID in
      let instances = presence.agents(across: [surfaceID], badgesEnabled: true)
      let activities = instances.compactMap { RemoteAgent.Activity(rawValue: $0.activity.rawValue) }
      let headline = RemotePushTracker.headline(activities)
      let headlineAgent = instances.first { $0.activity.rawValue == headline?.rawValue }?.agent
      let worktreeID = surfaceToItemID[surfaceID]
      let worktree = state.repositories.worktree(for: worktreeID)
      let repositoryName = state.repositories.repositoryID(for: worktreeID)
        .flatMap { state.repositories.repositories[id: $0]?.name }
      return RemotePushClient.SurfaceUpdate(
        surfaceID: surfaceID,
        activity: headline,
        agentName: headlineAgent?.displayName,
        runsClaude: headlineAgent == .claude,
        worktreeID: worktreeID.map { WorktreeStatusQueryResponse.encoded(id: $0.rawValue) },
        worktreeName: worktree?.name,
        repositoryName: repositoryName
      )
    }
  }
}
