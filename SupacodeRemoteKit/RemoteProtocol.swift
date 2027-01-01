import Foundation

/// Wire contract between the Mac app and the Supacode Remote iOS companion.
///
/// The companion reaches the Mac over SSH and runs the bundled `supacode` CLI,
/// which forwards these payloads verbatim from the app socket. The CLI links no
/// shared module (it stays dependency-light), so this module is the single
/// source of truth for the JSON shape on both ends that decode it.
public enum RemoteProtocol {
  /// Bumped on any breaking change to the DTOs below. The companion refuses to
  /// drive a Mac that reports a higher major version than it understands.
  public static let version = 1

  /// Additive revisions within `version`, which older companions ignore (they
  /// skip unknown keys). Revision 2 adds `RemoteSnapshot.sidebar`; revision 3
  /// adds `RemoteTab.view`; revision 4 adds `RemoteSnapshot.staleSince`;
  /// revision 5 adds `RemoteTab.since` and widget push registration.
  /// Bumping `version` instead would make every installed companion refuse
  /// the Mac.
  public static let revision = 5
  /// The first revision whose Mac tells widget tokens from alert tokens.
  public static let widgetPushRevision = 5

  /// Socket query resource names (`{"query": "<name>"}`).
  public enum Query {
    public static let snapshot = "remoteSnapshot"
    public static let attachInfo = "remoteAttachInfo"
    public static let registerDevice = "remoteRegisterDevice"
    public static let pushTest = "remotePushTest"
    /// Fork (remote send): `supacode remote send` stored a file; push it.
    public static let attachmentSent = "remoteAttachmentSent"
  }

  /// Socket query parameter keys.
  public enum Param {
    public static let surfaceID = "surfaceID"
    public static let token = "token"
    public static let environment = "environment"
    public static let deviceName = "deviceName"
    /// Fork (remote widget): `RemotePushTarget`; missing means an alert token.
    public static let kind = "kind"
    public static let attachmentName = "attachmentName"
    public static let attachmentMime = "attachmentMime"
    public static let caption = "caption"
  }

  /// Key under which the push payload carries `RemotePushPayload`.
  public static let pushPayloadKey = "supacode"
}

// MARK: - Snapshot.

/// Everything the companion's dashboard shows, in one poll.
public struct RemoteSnapshot: Codable, Equatable, Sendable {
  public var protocolVersion: Int
  /// `RemoteProtocol.revision` of the Mac that built this; nil before revision 2.
  public var protocolRevision: Int?
  public var hostName: String
  public var generatedAt: Date
  /// Every repository and worktree, archived ones included. Drives actions,
  /// the worktree detail and tabs.
  public var repositories: [RemoteRepository]
  /// The Mac sidebar exactly as it renders (revision 2+). Nil from an older
  /// Mac, where the companion falls back to its own `activityRank` sections.
  public var sidebar: SidebarPresentation?
  /// Fork (remote hardening, revision 4): set when the Mac app's main thread
  /// was too busy to build a fresh snapshot and the socket answered with the
  /// last one it built, which dates from this time (#101). Nil when fresh.
  public var staleSince: Date?

  public init(
    protocolVersion: Int = RemoteProtocol.version,
    protocolRevision: Int? = RemoteProtocol.revision,
    hostName: String,
    generatedAt: Date,
    repositories: [RemoteRepository],
    sidebar: SidebarPresentation? = nil,
    staleSince: Date? = nil
  ) {
    self.protocolVersion = protocolVersion
    self.protocolRevision = protocolRevision
    self.hostName = hostName
    self.generatedAt = generatedAt
    self.repositories = repositories
    self.sidebar = sidebar
    self.staleSince = staleSince
  }
}

public struct RemoteRepository: Codable, Equatable, Identifiable, Sendable {
  /// Percent-encoded repository ID, exactly as `supacode repo list` prints it
  /// and `supacode repo worktree-new -r` accepts it.
  public var id: String
  public var name: String
  /// Display path (remote repos: the path on their SSH host).
  public var path: String
  /// SSH host label for a repository that itself lives on a remote host.
  public var remoteHost: String?
  public var isGitRepository: Bool
  public var worktrees: [RemoteWorktree]

  public init(
    id: String,
    name: String,
    path: String,
    remoteHost: String?,
    isGitRepository: Bool,
    worktrees: [RemoteWorktree]
  ) {
    self.id = id
    self.name = name
    self.path = path
    self.remoteHost = remoteHost
    self.isGitRepository = isGitRepository
    self.worktrees = worktrees
  }
}

public struct RemoteWorktree: Codable, Equatable, Identifiable, Sendable {
  public enum Status: String, Codable, Sendable, CaseIterable {
    case main
    case pinned
    case unpinned
    case archived
  }

  /// Percent-encoded worktree ID, exactly as `supacode worktree list` prints it
  /// and `-w` accepts it.
  public var id: String
  public var name: String
  public var detail: String
  public var status: Status
  public var isFocused: Bool
  public var isMissing: Bool
  public var agents: [RemoteAgent]
  /// Any agent on this worktree is working (busy or compacting).
  public var isWorking: Bool
  public var hasError: Bool
  /// Commands an idle agent left running (the sidebar hourglass).
  public var backgroundCommands: [String]
  /// Open tabs. Empty when the worktree has never been opened on the Mac this launch.
  public var tabs: [RemoteTab]

  public init(
    id: String,
    name: String,
    detail: String,
    status: Status,
    isFocused: Bool,
    isMissing: Bool,
    agents: [RemoteAgent],
    isWorking: Bool,
    hasError: Bool,
    backgroundCommands: [String],
    tabs: [RemoteTab]
  ) {
    self.id = id
    self.name = name
    self.detail = detail
    self.status = status
    self.isFocused = isFocused
    self.isMissing = isMissing
    self.agents = agents
    self.isWorking = isWorking
    self.hasError = hasError
    self.backgroundCommands = backgroundCommands
    self.tabs = tabs
  }

  /// The most urgent agent activity on the worktree, for a single row badge.
  public var headlineActivity: RemoteAgent.Activity? {
    let order: [RemoteAgent.Activity] = [.awaitingInput, .error, .busy, .compacting, .idle]
    let present = Set(agents.map(\.activity))
    return order.first { present.contains($0) }
  }

  /// True when any agent is parked on the user.
  public var needsAttention: Bool {
    agents.contains { $0.activity == .awaitingInput || $0.activity == .error }
  }

  /// Legacy (pre-revision-2 Mac) only: with `RemoteSnapshot.sidebar` the Mac
  /// decides Active itself. Remove once every Mac sends revision 2.
  /// Belongs in the companion's Active section, mirroring the Mac sidebar's
  /// `SidebarActiveClassification`: any agent (idle included), an error, or
  /// commands left running. The Mac's unread signal isn't on the wire.
  public var isActive: Bool { activityRank != nil }

  /// Sort key for the Active section: 0 needs you, 1 working, 2 idle agent or
  /// background commands; `nil` when the worktree isn't active.
  public var activityRank: Int? {
    guard status != .archived else { return nil }
    if needsAttention || hasError { return 0 }
    if let rank = RemoteAgent.rank(agents) { return rank }
    return backgroundCommands.isEmpty ? nil : 2
  }
}

public struct RemoteTab: Codable, Equatable, Identifiable, Sendable {
  public enum Kind: String, Codable, Sendable {
    case terminal
    case browser
    case other
  }

  /// Tab UUID string, as `supacode tab list` prints it.
  public var id: String
  public var title: String
  public var kind: Kind
  public var isFocused: Bool
  /// The content (surface) UUID hosted by the tab; the zmx session is `supa-<surfaceID>`.
  public var surfaceID: String
  public var agents: [RemoteAgent]
  /// Fork (remote pager): a structured view the tab's process publishes
  /// (revision 3+), drawn natively instead of the terminal. Nil otherwise.
  public var view: RemoteTabView?
  /// Fork (remote widget): when the tab's agent entered its current state
  /// (revision 5+). Nil when the Mac app hasn't seen it change since launch.
  public var since: Date?

  public init(
    id: String,
    title: String,
    kind: Kind,
    isFocused: Bool,
    surfaceID: String,
    agents: [RemoteAgent],
    view: RemoteTabView? = nil,
    since: Date? = nil
  ) {
    self.id = id
    self.title = title
    self.kind = kind
    self.isFocused = isFocused
    self.surfaceID = surfaceID
    self.agents = agents
    self.view = view
    self.since = since
  }

  /// Runs Claude Code: the companion opens it as chat.
  public var runsClaude: Bool { agents.contains { $0.agent == "claude" } }

  /// Sort key putting agent tabs first: 0 needs you, 1 working, 2 idle, 3 no agent.
  public var activityRank: Int { RemoteAgent.rank(agents) ?? 3 }
}

extension [RemoteTab] {
  /// Agent tabs first by urgency; the Mac's tab order within each group.
  public var sortedByActivity: [RemoteTab] {
    enumerated()
      .sorted { ($0.element.activityRank, $0.offset) < ($1.element.activityRank, $1.offset) }
      .map(\.element)
  }
}

public struct RemoteAgent: Codable, Equatable, Hashable, Sendable {
  /// Mirrors `AgentPresenceFeature.Activity`.
  public enum Activity: String, Codable, Sendable, CaseIterable {
    case awaitingInput
    case busy
    case idle
    case error
    case compacting
  }

  /// `SkillAgent` raw value (`claude`, `codex`, ...).
  public var agent: String
  public var displayName: String
  public var activity: Activity

  public init(agent: String, displayName: String, activity: Activity) {
    self.agent = agent
    self.displayName = displayName
    self.activity = activity
  }

  /// Most urgent rank among `agents`: 0 needs you, 1 working, 2 idle; `nil` when empty.
  public static func rank(_ agents: [RemoteAgent]) -> Int? {
    agents.map { agent in
      switch agent.activity {
      case .awaitingInput, .error: 0
      case .busy, .compacting: 1
      case .idle: 2
      }
    }.min()
  }
}

// MARK: - Terminal attach.

/// What `supacode remote attach` needs to exec `zmx attach` against the same
/// session the Mac pane shows.
public struct RemoteAttachInfo: Codable, Equatable, Sendable {
  public var zmxPath: String
  /// The app's resolved zmx socket directory; exported as `ZMX_DIR` because an
  /// SSH login shell's `$TMPDIR` can differ from the GUI app's.
  public var zmxDir: String
  public var sessionName: String

  public init(zmxPath: String, zmxDir: String, sessionName: String) {
    self.zmxPath = zmxPath
    self.zmxDir = zmxDir
    self.sessionName = sessionName
  }
}

// MARK: - Push.

public enum RemotePushEnvironment: String, Codable, Sendable, CaseIterable {
  /// Xcode debug builds.
  case sandbox
  /// TestFlight and App Store builds.
  case production

  public var host: String {
    switch self {
    case .sandbox: "api.sandbox.push.apple.com"
    case .production: "api.push.apple.com"
    }
  }
}

/// Fork (remote widget): what a push token is for. The two never mix: APNs
/// rejects an alert sent to a widget's token and the reverse.
public enum RemotePushTarget: String, Codable, Sendable, CaseIterable {
  case alert
  case widget
}

public struct RemoteDevice: Codable, Equatable, Identifiable, Sendable {
  /// Hex APNs device token.
  public var token: String
  public var environment: RemotePushEnvironment
  public var name: String
  public var registeredAt: Date

  public var id: String { token }

  public init(token: String, environment: RemotePushEnvironment, name: String, registeredAt: Date) {
    self.token = token
    self.environment = environment
    self.name = name
    self.registeredAt = registeredAt
  }

  /// APNs tokens are hex; anything else is rejected before it reaches settings.
  public static func isValidToken(_ token: String) -> Bool {
    !token.isEmpty && token.count <= 200 && token.allSatisfy(\.isHexDigit)
  }
}

/// Custom data carried in every push under `RemoteProtocol.pushPayloadKey`.
public struct RemotePushPayload: Codable, Equatable, Sendable {
  public enum Kind: String, Codable, Sendable {
    case awaitingInput
    case finished
    case error
    case notification
    case test
  }

  public var kind: Kind
  /// Percent-encoded worktree ID (snapshot form).
  public var worktreeID: String?
  public var surfaceID: String?
  /// Fork (actionable pushes): the prompt the agent waits on. Absent from an
  /// older Mac, with actionable notifications off, and on every other kind.
  public var prompt: RemotePushPrompt?

  public init(kind: Kind, worktreeID: String?, surfaceID: String?, prompt: RemotePushPrompt? = nil) {
    self.kind = kind
    self.worktreeID = worktreeID
    self.surfaceID = surfaceID
    self.prompt = prompt
  }

  public init(from decoder: any Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    kind = try container.decode(Kind.self, forKey: .kind)
    worktreeID = try container.decodeIfPresent(String.self, forKey: .worktreeID)
    surfaceID = try container.decodeIfPresent(String.self, forKey: .surfaceID)
    // A prompt this build can't read (a newer Mac's) must not cost the tap
    // its tab: the push still opens the chat.
    prompt = try? container.decodeIfPresent(RemotePushPrompt.self, forKey: .prompt)
  }
}

// MARK: - Diagnostics.

/// One step of a connection check, on the phone or the Mac. The CLI writes the
/// same JSON by hand (`supacode remote doctor --json`), so keep the keys stable.
public struct RemoteDoctorCheck: Codable, Equatable, Identifiable, Sendable {
  public enum Status: String, Codable, Sendable {
    case pass
    case warn
    case fail
    /// Not run, because an earlier step it depends on failed.
    case skip
  }

  public var id: String
  public var title: String
  public var status: Status
  /// What was found, e.g. "Connection refused on port 22".
  public var detail: String
  /// What to do about a warning or failure; empty when nothing is needed.
  public var hint: String

  public init(id: String, title: String, status: Status, detail: String, hint: String = "") {
    self.id = id
    self.title = title
    self.status = status
    self.detail = detail
    self.hint = hint
  }
}

public struct RemoteDoctorReport: Codable, Equatable, Sendable {
  public var checks: [RemoteDoctorCheck]

  public init(checks: [RemoteDoctorCheck]) {
    self.checks = checks
  }

  /// Plain text for pasting into an issue or a chat.
  public static func text(for checks: [RemoteDoctorCheck]) -> String {
    checks.map { check in
      let mark =
        switch check.status {
        case .pass: "✓"
        case .warn: "!"
        case .fail: "✗"
        case .skip: "–"
        }
      var line = "\(mark) \(check.title): \(check.detail)"
      if !check.hint.isEmpty { line += "\n    → \(check.hint)" }
      return line
    }.joined(separator: "\n")
  }
}

// MARK: - Coding.

public enum RemoteCoding {
  public static func encoder() -> JSONEncoder {
    let encoder = JSONEncoder()
    encoder.dateEncodingStrategy = .iso8601
    encoder.outputFormatting = [.sortedKeys]
    return encoder
  }

  public static func decoder() -> JSONDecoder {
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601
    return decoder
  }
}
