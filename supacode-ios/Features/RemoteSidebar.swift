import Foundation
import SupacodeRemoteKit

/// The companion's list, section by section, ready to draw. Built from the
/// Mac's `SidebarPresentation` so the phone shows the Mac sidebar as is:
/// Pinned, Active, repository groups and repositories in the Mac's order. An
/// older Mac without one gets the legacy layout, through the same row type.
struct RemoteSidebarSection: Equatable, Identifiable, Sendable {
  enum Kind: Equatable, Sendable {
    case pinned
    case active
    /// A repository group header; its repositories follow unless collapsed.
    case group(name: String, isCollapsed: Bool, repositoryCount: Int)
    case repository(SidebarPresentation.Repository)
  }

  var kind: Kind
  var rows: [SidebarRowPresentation]

  var id: String {
    switch kind {
    case .pinned: "pinned"
    case .active: "active"
    case .group(let name, _, _): "group-\(name)"
    case .repository(let repository): "repo-\(repository.id)"
    }
  }
}

enum RemoteSidebarLayout {
  /// Sections for `snapshot`. `groupOverrides` holds the user's local expand
  /// (false) / collapse (true) choices; a group without one follows the Mac.
  /// Archived worktrees are appended to their repository when `showArchived`.
  static func sections(
    for snapshot: RemoteSnapshot,
    showArchived: Bool,
    groupOverrides: [String: Bool]
  ) -> [RemoteSidebarSection] {
    var sections =
      if let sidebar = snapshot.sidebar {
        sections(from: sidebar, groupOverrides: groupOverrides)
      } else {
        legacySections(for: snapshot)
      }
    if showArchived {
      appendArchived(from: snapshot, to: &sections)
    }
    return sections
  }

  static func sections(from sidebar: SidebarPresentation, groupOverrides: [String: Bool]) -> [RemoteSidebarSection] {
    var result: [RemoteSidebarSection] = []
    var hiddenRepositoryIDs: Set<String> = []
    let rows = { (ids: [String]) in ids.compactMap { sidebar.rows[$0] } }
    for section in sidebar.sections {
      switch section {
      case .pinned(let ids):
        if !ids.isEmpty { result.append(.init(kind: .pinned, rows: rows(ids))) }
      case .active(let ids):
        if !ids.isEmpty { result.append(.init(kind: .active, rows: rows(ids))) }
      case .repositoryGroup(let name, let isCollapsed, let repositoryIDs):
        let collapsed = groupOverrides[name] ?? isCollapsed
        if collapsed { hiddenRepositoryIDs.formUnion(repositoryIDs) }
        result.append(
          .init(kind: .group(name: name, isCollapsed: collapsed, repositoryCount: repositoryIDs.count), rows: [])
        )
      case .repository(let repository):
        guard !hiddenRepositoryIDs.contains(repository.id) else { continue }
        result.append(.init(kind: .repository(repository), rows: rows(repository.rowIDs)))
      }
    }
    return result
  }

  /// Pre-revision-2 Mac: the companion's own Active rule and raw order.
  static func legacySections(for snapshot: RemoteSnapshot) -> [RemoteSidebarSection] {
    var active: [(rank: Int, row: SidebarRowPresentation)] = []
    var repositories: [RemoteSidebarSection] = []
    for repository in snapshot.repositories {
      var rows: [SidebarRowPresentation] = []
      for worktree in repository.worktrees where worktree.status != .archived {
        if let rank = worktree.activityRank {
          active.append((rank, legacyRow(worktree, repository: repository, inHighlight: true)))
        } else {
          rows.append(legacyRow(worktree, repository: repository, inHighlight: false))
        }
      }
      let entry = SidebarPresentation.Repository(
        id: repository.id,
        title: repository.name,
        tint: nil,
        hostLabel: repository.remoteHost,
        isGitRepository: repository.isGitRepository,
        rowIDs: rows.map(\.id)
      )
      repositories.append(.init(kind: .repository(entry), rows: rows))
    }
    let activeRows =
      active
      .sorted { ($0.rank, $0.row.title.lowercased(), $0.row.id) < ($1.rank, $1.row.title.lowercased(), $1.row.id) }
      .map(\.row)
    return (activeRows.isEmpty ? [] : [.init(kind: .active, rows: activeRows)]) + repositories
  }

  static func appendArchived(from snapshot: RemoteSnapshot, to sections: inout [RemoteSidebarSection]) {
    for repository in snapshot.repositories {
      let archived = repository.worktrees.filter { $0.status == .archived }
      guard !archived.isEmpty,
        let index = sections.firstIndex(where: {
          if case .repository(let entry) = $0.kind { entry.id == repository.id } else { false }
        })
      else { continue }
      sections[index].rows += archived.map { legacyRow($0, repository: repository, inHighlight: false) }
    }
  }

  /// A row from the legacy per-worktree fields (older Mac, archived rows).
  static func legacyRow(_ worktree: RemoteWorktree, repository: RemoteRepository, inHighlight: Bool)
    -> SidebarRowPresentation
  {
    let subtitle: SidebarRowPresentation.Subtitle =
      if worktree.status == .archived {
        .plain("Archived")
      } else if inHighlight {
        .highlight(repo: repository.name, repoTint: nil, trail: nil, hostLabel: repository.remoteHost)
      } else {
        .none
      }
    return SidebarRowPresentation(
      id: worktree.id,
      repositoryID: repository.id,
      isFolder: !repository.isGitRepository,
      title: worktree.name,
      subtitle: subtitle,
      accent: worktree.status == .main ? .main : worktree.status == .pinned ? .pinned : .default,
      isPinned: worktree.status == .pinned,
      isMain: worktree.status == .main,
      isMissing: worktree.isMissing,
      isBusy: worktree.isWorking,
      agents: worktree.agents.map(legacyAgent),
      backgroundCommands: worktree.backgroundCommands
    )
  }

  static func legacyAgent(_ agent: RemoteAgent) -> SidebarRowPresentation.Agent {
    SidebarRowPresentation.Agent(
      agentID: agent.agent,
      displayName: agent.displayName,
      // `SkillAgent.assetName`: `<raw>-mark`, except Claude Code.
      assetName: agent.agent == "claude" ? "claude-code-mark" : "\(agent.agent)-mark",
      activity: SidebarRowPresentation.Agent.Activity(rawValue: agent.activity.rawValue) ?? .idle
    )
  }
}
