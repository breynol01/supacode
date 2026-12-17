import Foundation

/// What a sidebar shows, already decided by the Mac: section order, the Pinned
/// and Active hoists, repository groups and every row's display data.
///
/// One presentation, two renderers. The Mac's sidebar rows and the Supacode
/// Remote list both draw a `SidebarRowPresentation` through the shared
/// `SupacodeUI` components, so a row feature added on the Mac reaches the phone
/// without a second implementation. Values are semantic tokens (an accent, a
/// level, a tint name), never colors: each platform maps them to system colors.
public struct SidebarPresentation: Codable, Equatable, Sendable {
  public enum Section: Codable, Equatable, Sendable {
    case pinned(rowIDs: [String])
    case active(rowIDs: [String])
    /// Header of a user-defined repository group. Its repositories follow as
    /// `.repository` sections, and are omitted while the group is collapsed.
    case repositoryGroup(name: String, isCollapsed: Bool, repositoryIDs: [String])
    case repository(Repository)
  }

  public struct Repository: Codable, Equatable, Sendable, Identifiable {
    /// Percent-encoded repository ID (`RemoteRepository.id`).
    public var id: String
    public var title: String
    public var tint: SidebarRowPresentation.Tint?
    /// `[user@]host[:port]` for a repository on an SSH host.
    public var hostLabel: String?
    public var isGitRepository: Bool
    /// Rows still in this section, in the Mac's order (main, pinned, pending,
    /// unpinned). Rows hoisted into Pinned or Active are not repeated here.
    public var rowIDs: [String]
    /// Rows of this repository shown in the Pinned and Active sections instead.
    public var hoistedPinnedCount: Int
    public var hoistedActiveCount: Int

    public init(
      id: String,
      title: String,
      tint: SidebarRowPresentation.Tint?,
      hostLabel: String?,
      isGitRepository: Bool,
      rowIDs: [String],
      hoistedPinnedCount: Int = 0,
      hoistedActiveCount: Int = 0
    ) {
      self.id = id
      self.title = title
      self.tint = tint
      self.hostLabel = hostLabel
      self.isGitRepository = isGitRepository
      self.rowIDs = rowIDs
      self.hoistedPinnedCount = hoistedPinnedCount
      self.hoistedActiveCount = hoistedActiveCount
    }

    /// `+2 pinned, +1 active`, or nil when nothing is hoisted.
    public var hoistSummary: String? {
      var parts: [String] = []
      if hoistedPinnedCount > 0 { parts.append("+\(hoistedPinnedCount) pinned") }
      if hoistedActiveCount > 0 { parts.append("+\(hoistedActiveCount) active") }
      return parts.isEmpty ? nil : parts.joined(separator: ", ")
    }
  }

  public var sections: [Section]
  /// Every row any section references, keyed by row ID.
  public var rows: [String: SidebarRowPresentation]

  public init(sections: [Section], rows: [String: SidebarRowPresentation]) {
    self.sections = sections
    self.rows = rows
  }

  public static let empty = SidebarPresentation(sections: [], rows: [:])

  /// Row IDs in display order, across every section.
  public var orderedRowIDs: [String] {
    sections.flatMap { section -> [String] in
      switch section {
      case .pinned(let rowIDs), .active(let rowIDs): rowIDs
      case .repository(let repository): repository.rowIDs
      case .repositoryGroup: []
      }
    }
  }
}

/// Everything one sidebar row displays. Built on the Mac from the row's state
/// (`SidebarItemFeature.State.rowPresentation`), drawn by `SidebarRowContent`.
public struct SidebarRowPresentation: Codable, Equatable, Sendable, Identifiable {
  /// Percent-encoded worktree ID, the same as `RemoteWorktree.id`.
  public var id: String
  public var repositoryID: String
  /// A plain folder repository rather than a git worktree.
  public var isFolder: Bool
  public var title: String
  public var subtitle: Subtitle
  public var accent: Accent
  /// User-picked title tint.
  public var tint: Tint?
  /// Role label of a pinned row (e.g. "backlog"), drawn as a badge after the title.
  public var role: String?
  public var isPinned: Bool
  public var isMain: Bool
  /// SSH host of a remote folder row, shown as a `wifi` glyph.
  public var hostLabel: String?
  public var isMissing: Bool
  /// Every tab is hibernated.
  public var isDormant: Bool
  /// Shimmer: a lifecycle step, Ghostty progress or an agent turn is running.
  public var isBusy: Bool
  public var lifecycle: Lifecycle
  public var pullRequestIcon: PullRequestIcon
  public var checks: CheckState?
  public var pullRequest: PullRequestBadge?
  public var diff: DiffStats?
  public var context: ContextUsage?
  /// Attention-worthy agents first, as the Mac sorts them.
  public var agents: [Agent]
  /// Commands an idle agent left running (the hourglass).
  public var backgroundCommands: [String]
  /// One tint per running user script (the ping dot).
  public var runningScriptTints: [Tint]
  /// Unread notification arrivals across the row's surfaces.
  public var unreadCount: Int

  public init(
    id: String,
    repositoryID: String,
    isFolder: Bool = false,
    title: String,
    subtitle: Subtitle = .none,
    accent: Accent = .default,
    tint: Tint? = nil,
    role: String? = nil,
    isPinned: Bool = false,
    isMain: Bool = false,
    hostLabel: String? = nil,
    isMissing: Bool = false,
    isDormant: Bool = false,
    isBusy: Bool = false,
    lifecycle: Lifecycle = .idle,
    pullRequestIcon: PullRequestIcon = .branch,
    checks: CheckState? = nil,
    pullRequest: PullRequestBadge? = nil,
    diff: DiffStats? = nil,
    context: ContextUsage? = nil,
    agents: [Agent] = [],
    backgroundCommands: [String] = [],
    runningScriptTints: [Tint] = [],
    unreadCount: Int = 0
  ) {
    self.id = id
    self.repositoryID = repositoryID
    self.isFolder = isFolder
    self.title = title
    self.subtitle = subtitle
    self.accent = accent
    self.tint = tint
    self.role = role
    self.isPinned = isPinned
    self.isMain = isMain
    self.hostLabel = hostLabel
    self.isMissing = isMissing
    self.isDormant = isDormant
    self.isBusy = isBusy
    self.lifecycle = lifecycle
    self.pullRequestIcon = pullRequestIcon
    self.checks = checks
    self.pullRequest = pullRequest
    self.diff = diff
    self.context = context
    self.agents = agents
    self.backgroundCommands = backgroundCommands
    self.runningScriptTints = runningScriptTints
    self.unreadCount = unreadCount
  }

  public var hasUnread: Bool { unreadCount > 0 }

  /// The most urgent agent activity, for one-line summaries.
  public var headline: Agent.Activity? { Agent.Activity.headline(of: agents.map(\.activity)) }

  // MARK: - Tokens.

  public enum Subtitle: Codable, Equatable, Sendable {
    case none
    /// The standard per-repository subtitle, painted in the row's accent.
    case plain(String)
    /// Pinned/Active subtitle: `repo · host · trail`. `repo` paints with
    /// `repoTint`, `trail` with the row's accent.
    case highlight(repo: String, repoTint: Tint?, trail: String?, hostLabel: String?)
  }

  public enum Accent: String, Codable, Equatable, Sendable {
    case `default`
    case main
    case pinned
  }

  /// Named system colors, or a user-picked `#RRGGBB`. Same strings as the
  /// Mac's `RepositoryColor` wire format.
  public enum Tint: Codable, Equatable, Hashable, Sendable {
    case red, orange, yellow, green, teal, blue, purple
    case custom(String)

    public var rawValue: String {
      switch self {
      case .red: "red"
      case .orange: "orange"
      case .yellow: "yellow"
      case .green: "green"
      case .teal: "teal"
      case .blue: "blue"
      case .purple: "purple"
      case .custom(let hex): hex
      }
    }

    public init?(rawValue: String) {
      switch rawValue.lowercased() {
      case "red": self = .red
      case "orange": self = .orange
      case "yellow": self = .yellow
      case "green": self = .green
      case "teal": self = .teal
      case "blue": self = .blue
      case "purple": self = .purple
      default:
        guard rawValue.hasPrefix("#") else { return nil }
        self = .custom(rawValue.uppercased())
      }
    }

    public init(from decoder: any Decoder) throws {
      let container = try decoder.singleValueContainer()
      let raw = try container.decode(String.self)
      guard let tint = Tint(rawValue: raw) else {
        throw DecodingError.dataCorruptedError(in: container, debugDescription: "Unrecognized tint: \(raw)")
      }
      self = tint
    }

    public func encode(to encoder: any Encoder) throws {
      var container = encoder.singleValueContainer()
      try container.encode(rawValue)
    }
  }

  public enum Lifecycle: String, Codable, Equatable, Sendable {
    case idle
    case pending
    case archiving
    case deleting
  }

  public enum PullRequestIcon: String, Codable, Equatable, Sendable {
    case branch
    case open
    case draft
    case queued
    case merged
    case closed

    public var assetName: String {
      switch self {
      case .branch: "git-branch"
      case .open: "git-pull-request"
      case .draft: "git-pull-request-draft"
      case .queued: "git-merge-queue"
      case .merged: "git-merge"
      case .closed: "git-pull-request-closed"
      }
    }

    public var statusDescription: String {
      switch self {
      case .branch: "No linked pull request"
      case .open: "Pull request open"
      case .draft: "Pull request in draft"
      case .queued: "Pull request in merge queue"
      case .merged: "Pull request merged"
      case .closed: "Pull request closed"
      }
    }
  }

  public enum CheckState: String, Codable, Equatable, Sendable {
    case passing
    case failing
    case inProgress

    public var statusDescription: String {
      switch self {
      case .passing: "Checks passed"
      case .failing: "Checks failed"
      case .inProgress: "Checks in progress"
      }
    }
  }

  public enum ReviewState: String, Codable, Equatable, Sendable {
    case approved
    case changesRequested
    case reviewRequired

    public var label: String {
      switch self {
      case .approved: "Approved"
      case .changesRequested: "Changes requested"
      case .reviewRequired: "Review required"
      }
    }
  }

  public struct PullRequestBadge: Codable, Equatable, Sendable {
    /// `#123`, `Merged`, … exactly as the Mac badge reads.
    public var text: String
    public var review: ReviewState?

    public init(text: String, review: ReviewState?) {
      self.text = text
      self.review = review
    }
  }

  public struct DiffStats: Codable, Equatable, Sendable {
    public var added: Int
    public var removed: Int

    public init(added: Int, removed: Int) {
      self.added = added
      self.removed = removed
    }
  }

  /// How much of an agent's context window the deepest session has used.
  public struct ContextUsage: Codable, Equatable, Sendable {
    public enum Level: String, Codable, Equatable, Sendable {
      case normal
      case elevated
      case critical

      /// The one place the 60% / 85% thresholds live.
      public init(usedPercent: Int) {
        switch usedPercent {
        case ..<60: self = .normal
        case 60..<85: self = .elevated
        default: self = .critical
        }
      }
    }

    public var percent: Int
    public var level: Level { Level(usedPercent: percent) }
    public var fraction: Double { Double(min(100, max(0, percent))) / 100 }

    public init(percent: Int) {
      self.percent = percent
    }
  }

  public struct Agent: Codable, Equatable, Hashable, Sendable {
    /// Mirrors the Mac's `AgentPresenceFeature.Activity` (and `RemoteAgent.Activity`).
    public enum Activity: String, Codable, Equatable, Hashable, Sendable, CaseIterable {
      case awaitingInput
      case busy
      case idle
      case error
      case compacting

      /// The most urgent of `activities`: input, then error, busy, compacting, idle.
      public static func headline(of activities: [Activity]) -> Activity? {
        let order: [Activity] = [.awaitingInput, .error, .busy, .compacting, .idle]
        let present = Set(activities)
        return order.first { present.contains($0) }
      }
    }

    /// `SkillAgent` raw value (`claude`, `codex`, ...).
    public var agentID: String
    public var displayName: String
    /// Image name of the agent's mark in the `SupacodeUI` asset catalog.
    public var assetName: String
    public var activity: Activity

    public init(agentID: String, displayName: String, assetName: String, activity: Activity) {
      self.agentID = agentID
      self.displayName = displayName
      self.assetName = assetName
      self.activity = activity
    }

    /// Tooltip and VoiceOver text.
    public var activityDescription: String {
      switch activity {
      case .error: "\(displayName) stopped on an error"
      case .compacting: "\(displayName) is compacting context"
      case .awaitingInput: "\(displayName) is waiting for you"
      case .busy: "\(displayName) is working"
      case .idle: displayName
      }
    }
  }
}
