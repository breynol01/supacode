import Foundation

/// Fork (remote widget): what the Home Screen widget shows, projected from a
/// `RemoteSnapshot`. Small enough to cache in the App Group.
public struct WidgetSummary: Codable, Equatable, Sendable {
  public enum State: String, Codable, Sendable, CaseIterable {
    case waiting
    case error
    case working
    case idle

    /// Busy and compacting are one state: neither is worth a refresh.
    public init(_ activity: RemoteAgent.Activity) {
      switch activity {
      case .awaitingInput: self = .waiting
      case .error: self = .error
      case .busy, .compacting: self = .working
      case .idle: self = .idle
      }
    }

    public var needsYou: Bool { self == .waiting || self == .error }

    /// Display order: needs you, working, idle.
    var rank: Int {
      switch self {
      case .waiting, .error: 0
      case .working: 1
      case .idle: 2
      }
    }
  }

  /// One agent tab, or one pinned worktree with nothing going on.
  public struct Row: Codable, Equatable, Identifiable, Sendable {
    public var worktreeID: String
    /// Nil for an idle pinned worktree, which opens as a worktree.
    public var surfaceID: String?
    public var title: String
    public var repositoryName: String?
    public var state: State
    /// When the tab entered `state`; nil when the Mac doesn't know.
    public var since: Date?
    public var isPinned: Bool
    public var contextPercent: Int?
    public var pullRequest: String?
    public var unreadCount: Int

    public var id: String { surfaceID ?? worktreeID }
    public var link: RemoteDeepLink { .open(worktreeID: worktreeID, surfaceID: surfaceID) }

    public init(
      worktreeID: String,
      surfaceID: String?,
      title: String,
      repositoryName: String? = nil,
      state: State,
      since: Date? = nil,
      isPinned: Bool = false,
      contextPercent: Int? = nil,
      pullRequest: String? = nil,
      unreadCount: Int = 0
    ) {
      self.worktreeID = worktreeID
      self.surfaceID = surfaceID
      self.title = title
      self.repositoryName = repositoryName
      self.state = state
      self.since = since
      self.isPinned = isPinned
      self.contextPercent = contextPercent
      self.pullRequest = pullRequest
      self.unreadCount = unreadCount
    }
  }

  public var hostName: String
  /// When the Mac built the data, so the widget never overstates its freshness.
  public var updatedAt: Date
  public var rows: [Row]

  public init(hostName: String, updatedAt: Date, rows: [Row]) {
    self.hostName = hostName
    self.updatedAt = updatedAt
    self.rows = rows
  }

  public init(snapshot: RemoteSnapshot) {
    var rows: [Row] = []
    for repository in snapshot.repositories {
      for worktree in repository.worktrees where worktree.status != .archived {
        rows += Self.rows(for: worktree, in: repository, sidebar: snapshot.sidebar?.rows[worktree.id])
      }
    }
    let sorted = rows.enumerated().sorted { lhs, rhs in
      // An unknown start predates the Mac app's launch, so it's the longest.
      let left = (lhs.element.state.rank, lhs.element.since ?? .distantPast, lhs.offset)
      let right = (rhs.element.state.rank, rhs.element.since ?? .distantPast, rhs.offset)
      return left < right
    }
    self.init(
      hostName: snapshot.hostName,
      updatedAt: snapshot.staleSince ?? snapshot.generatedAt,
      rows: sorted.map(\.element)
    )
  }

  private static func rows(
    for worktree: RemoteWorktree,
    in repository: RemoteRepository,
    sidebar: SidebarRowPresentation?
  ) -> [Row] {
    let isPinned = sidebar?.isPinned ?? (worktree.status == .pinned)
    func row(_ state: State, surfaceID: String?, since: Date?) -> Row {
      Row(
        worktreeID: worktree.id,
        surfaceID: surfaceID,
        title: sidebar?.title ?? worktree.name,
        repositoryName: repository.name,
        state: state,
        since: since,
        isPinned: isPinned,
        contextPercent: sidebar?.context?.percent,
        pullRequest: sidebar?.pullRequest?.text,
        unreadCount: sidebar?.unreadCount ?? 0
      )
    }
    let active: [Row] = worktree.tabs.compactMap { tab in
      let states = tab.agents.map { State($0.activity) }
      let order: [State] = [.waiting, .error, .working]
      guard let state = order.first(where: states.contains) else { return nil }
      return row(state, surfaceID: tab.surfaceID, since: tab.since)
    }
    if !active.isEmpty { return active }
    return isPinned ? [row(.idle, surfaceID: nil, since: nil)] : []
  }

  public var needsYouCount: Int { rows.count { $0.state.needsYou } }
  public var workingCount: Int { rows.count { $0.state == .working } }

  /// The rows that fit, and how many don't.
  public func fitting(_ limit: Int) -> (rows: ArraySlice<Row>, overflow: Int) {
    (rows.prefix(limit), max(0, rows.count - limit))
  }

  /// Whether both would draw the same rows; the time alone isn't worth a reload.
  public func showsSame(as other: WidgetSummary?) -> Bool {
    hostName == other?.hostName && rows == other?.rows
  }
}
