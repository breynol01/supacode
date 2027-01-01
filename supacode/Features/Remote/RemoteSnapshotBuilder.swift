import Foundation
import IdentifiedCollections
import SupacodeRemoteKit
import SupacodeSettingsShared

/// Projects app state into the companion's `RemoteSnapshot`.
///
/// Pure over its inputs (the layout lookup is injected) so it can be tested
/// with a seeded `RepositoriesFeature.State` and presence state. Agent badges
/// are always reported, independent of the Mac's badge toggle: the companion
/// has no other way to see what an agent is doing.
enum RemoteSnapshotBuilder {
  static func build(
    repositories: RepositoriesFeature.State,
    presence: AgentPresenceFeature.State,
    layout: (Worktree.ID) -> PaneLayout?,
    hostName: String,
    now: Date,
    hideSubtitleOnMatch: Bool = true,
    views: [UUID: RemoteTabView] = [:],
    since: [UUID: Date] = [:]
  ) -> RemoteSnapshot {
    let focusedWorktreeID = repositories.selectedWorktreeID
    let remoteRepositories = repositories.repositories.map { repository in
      RemoteRepository(
        id: WorktreeStatusQueryResponse.encoded(id: repository.id.rawValue),
        name: repository.name,
        path: repository.rootURL.path(percentEncoded: false),
        remoteHost: repository.host?.authority,
        isGitRepository: repository.isGitRepository,
        worktrees: repository.worktrees.map { worktree in
          let status = repositories.sidebar.status(
            of: worktree.id,
            in: repository.id,
            isMain: repositories.isMainWorktree(worktree)
          )
          return worktreeSnapshot(
            worktree,
            status: status,
            isFocused: worktree.id == focusedWorktreeID,
            layout: layout(worktree.id),
            presence: presence,
            views: views,
            since: since
          )
        }
      )
    }
    return RemoteSnapshot(
      hostName: hostName,
      generatedAt: now,
      repositories: remoteRepositories,
      // Fork (shared sidebar): the sidebar exactly as the Mac draws it.
      sidebar: repositories.sidebarPresentation(hideSubtitleOnMatch: hideSubtitleOnMatch)
    )
  }

  static func worktreeSnapshot(
    _ worktree: Worktree,
    status: SidebarState.WorktreeStatus,
    isFocused: Bool,
    layout: PaneLayout?,
    presence: AgentPresenceFeature.State,
    views: [UUID: RemoteTabView] = [:],
    since: [UUID: Date] = [:]
  ) -> RemoteWorktree {
    let focusedTabID = layout?.focusedPaneID.flatMap { layout?.panes[id: $0]?.selectedTabID }
    let tabs: [RemoteTab] =
      layout?.panes.flatMap { pane in
        pane.tabs.map { tab in
          let surfaceID = tab.content.id.rawValue
          return RemoteTab(
            id: tab.id.rawValue.uuidString,
            title: tab.customTitle ?? tab.title,
            kind: tabKind(tab.content.kind),
            isFocused: tab.id == focusedTabID,
            surfaceID: surfaceID.uuidString,
            agents: remoteAgents(presence.agents(across: [surfaceID], badgesEnabled: true)),
            // Fork (remote pager): a view the tab's process publishes.
            view: views[surfaceID],
            since: since[surfaceID]
          )
        }
      } ?? []
    let surfaceIDs = layout?.panes.flatMap { $0.tabs.map(\.content.id.rawValue) } ?? []
    let row = presence.rowSnapshot(across: surfaceIDs, badgesEnabled: true)
    return RemoteWorktree(
      id: WorktreeStatusQueryResponse.encoded(id: worktree.id.rawValue),
      name: worktree.name,
      detail: worktree.detail,
      status: RemoteWorktree.Status(rawValue: status.rawValue) ?? .unpinned,
      isFocused: isFocused,
      isMissing: worktree.isMissing,
      agents: remoteAgents(row.agents),
      isWorking: row.isWorking,
      hasError: row.hasError,
      backgroundCommands: row.backgroundCommands,
      tabs: tabs
    )
  }

  static func remoteAgents(_ instances: [AgentPresenceFeature.AgentInstance]) -> [RemoteAgent] {
    instances.map { instance in
      RemoteAgent(
        agent: instance.agent.rawValue,
        displayName: instance.agent.displayName,
        activity: RemoteAgent.Activity(rawValue: instance.activity.rawValue) ?? .idle
      )
    }
  }

  /// By raw value rather than an exhaustive switch, so other fork branches that
  /// add content kinds (the browser pane) merge without touching this file.
  static func tabKind(_ kind: ContentKind) -> RemoteTab.Kind {
    RemoteTab.Kind(rawValue: kind.rawValue) ?? .other
  }
}
