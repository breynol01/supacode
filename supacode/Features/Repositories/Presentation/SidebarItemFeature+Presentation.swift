import Foundation
import SupacodeRemoteKit
import SupacodeSettingsShared

/// Where a row sits, which changes its subtitle but not its data: the Pinned
/// and Active sections carry the repository tag, the sole main row hides its
/// subtitle, a branch-nested row shows only its last branch component.
struct SidebarRowPlacement: Equatable, Sendable {
  var hideSubtitle: Bool = false
  var hideSubtitleOnMatch: Bool = true
  var highlight: SidebarHighlightRepoTag?
  var displayNameOverride: String?
  /// False while a drag is in flight, so PR badges don't flicker under it.
  var showsPullRequestInfo: Bool = true
}

// Fork (shared sidebar): the single projection from a row's state to what both
// the Mac sidebar and Supacode Remote draw. A new display field on
// `SidebarItemFeature.State` must land here (the coverage test enforces it).
extension SidebarItemFeature.State {
  /// Reads only display fields, so a view computing it is not invalidated by
  /// drag or focus bookkeeping (`isDragging`, `shouldFocusTerminal`, ...).
  func rowPresentation(_ placement: SidebarRowPlacement = .init()) -> SidebarRowPresentation {
    let resolved = ResolvedRowDisplay(
      kind: kind,
      branchName: placement.displayNameOverride ?? branchName,
      worktreeName: sidebarDisplayName,
      isMainWorktree: isMainWorktree,
      isPinned: isPinned,
      hideSubtitle: placement.hideSubtitle,
      hideSubtitleOnMatch: placement.hideSubtitleOnMatch,
      highlightSubtitle: placement.highlight,
      customTitle: customTitle,
      customTint: customTint
    )
    let display = WorktreePullRequestDisplay(
      worktreeName: branchName,
      pullRequest: placement.showsPullRequestInfo ? pullRequest : nil
    )
    let added = addedLines ?? 0
    let removed = removedLines ?? 0
    return SidebarRowPresentation(
      id: WorktreeStatusQueryResponse.encoded(id: id.rawValue),
      repositoryID: WorktreeStatusQueryResponse.encoded(id: repositoryID.rawValue),
      isFolder: kind == .folder,
      title: resolved.name,
      subtitle: resolved.subtitle.presentation,
      accent: resolved.accent.presentation,
      tint: customTint?.presentation,
      role: role,
      isPinned: isPinned,
      isMain: isMainWorktree,
      hostLabel: kind == .folder ? host?.displayAuthority : nil,
      isMissing: isMissing,
      isDormant: allTabsDormant,
      isBusy: lifecycle.isBusy || isTaskRunning,
      lifecycle: lifecycle.presentation,
      pullRequestIcon: SidebarPullRequestIcon.resolve(display.pullRequest).presentation,
      checks: SidebarCheckBadgeState.resolve(display.pullRequest)?.presentation,
      pullRequest: display.pullRequestBadgeStyle.map {
        .init(text: $0.text, review: display.pullRequest?.reviewStatus?.presentation)
      },
      diff: added + removed > 0 ? .init(added: added, removed: removed) : nil,
      context: contextUsedPercent.map { .init(percent: $0) },
      agents: agentSnapshot.agents.map(\.presentation),
      backgroundCommands: agentSnapshot.backgroundCommands,
      runningScriptTints: runningScripts.map(\.tint.presentation),
      unreadCount: unreadCount
    )
  }

  /// Outstanding unread arrivals; at least 1 whenever the dot shows.
  var unreadCount: Int {
    guard hasUnseenNotifications else { return 0 }
    return max(1, unseenSurfaces.reduce(0) { $0 + $1.count })
  }
}

// MARK: - Token mapping.

extension ResolvedRowDisplay.Subtitle {
  var presentation: SidebarRowPresentation.Subtitle {
    switch self {
    case .none: .none
    case .plain(let text): .plain(text)
    case .highlight(let repo, let repoColor, let trail, let hostInfo):
      .highlight(repo: repo, repoTint: repoColor?.presentation, trail: trail, hostLabel: hostInfo)
    }
  }
}

extension WorktreeAccent {
  var presentation: SidebarRowPresentation.Accent {
    switch self {
    case .default: .default
    case .main: .main
    case .pinned: .pinned
    }
  }
}

extension RepositoryColor {
  var presentation: SidebarRowPresentation.Tint {
    SidebarRowPresentation.Tint(rawValue: rawValue) ?? .custom(rawValue)
  }
}

extension SidebarItemFeature.State.Lifecycle {
  var presentation: SidebarRowPresentation.Lifecycle {
    switch self {
    case .idle: .idle
    case .pending: .pending
    case .archiving: .archiving
    case .deleting, .deletingScript: .deleting
    }
  }
}

extension SidebarPullRequestIcon {
  var presentation: SidebarRowPresentation.PullRequestIcon {
    switch self {
    case .branch: .branch
    case .open: .open
    case .draft: .draft
    case .queued: .queued
    case .merged: .merged
    case .closed: .closed
    }
  }
}

extension SidebarCheckBadgeState {
  var presentation: SidebarRowPresentation.CheckState {
    switch self {
    case .passing: .passing
    case .failing: .failing
    case .inProgress: .inProgress
    }
  }
}

extension PullRequestReviewDecision {
  var presentation: SidebarRowPresentation.ReviewState {
    switch self {
    case .approved: .approved
    case .changesRequested: .changesRequested
    case .reviewRequired: .reviewRequired
    }
  }
}

extension AgentPresenceFeature.AgentInstance {
  var presentation: SidebarRowPresentation.Agent {
    SidebarRowPresentation.Agent(
      agentID: agent.rawValue,
      displayName: agent.displayName,
      assetName: agent.assetName,
      activity: SidebarRowPresentation.Agent.Activity(rawValue: activity.rawValue) ?? .idle
    )
  }
}
