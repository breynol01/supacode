import Foundation

/// Fork (remote pager): a structured view a terminal tab publishes for the
/// companion, so the phone can draw it natively instead of mirroring the
/// pane's text.
///
/// A process running in a tab writes a descriptor to
/// `~/.supacode/remote-views/<SUPACODE_SURFACE_ID>.json`
/// (`{"kind": "<kind>", "source": "<absolute path to a JSON file>"}`) and
/// removes it on exit. The Mac marks that tab with `RemoteTab.view`, and
/// `supacode remote view --surface <id>` prints the source file.
public struct RemoteTabView: RawRepresentable, Codable, Hashable, Sendable {
  public var rawValue: String

  public init(rawValue: String) {
    self.rawValue = rawValue
  }

  public init(from decoder: any Decoder) throws {
    rawValue = try decoder.singleValueContainer().decode(String.self)
  }

  public func encode(to encoder: any Encoder) throws {
    var container = encoder.singleValueContainer()
    try container.encode(rawValue)
  }

  /// The `/side` panel of the Claude Code sidebar mod (`SidePanel`).
  public static let claudeSidebar = RemoteTabView(rawValue: "claude-sidebar")

  /// Kinds this build can draw; any other kind falls back to the terminal.
  public var isSupported: Bool { self == .claudeSidebar }
}

/// Descriptor a tab's process writes under `RemoteViewDescriptor.directory`.
public struct RemoteViewDescriptor: Codable, Equatable, Sendable {
  /// Relative to the user's home directory.
  public static let directory = ".supacode/remote-views"

  public var kind: RemoteTabView
  public var source: String

  public init(kind: RemoteTabView, source: String) {
    self.kind = kind
    self.source = source
  }
}

/// The Claude Code sidebar mod's snapshot (`SidebarData` in the mod), as the
/// phone draws it. Every field is optional and statuses stay strings, so a
/// newer mod's data still decodes.
public struct SidePanel: Codable, Equatable, Sendable {
  public struct Goal: Codable, Equatable, Sendable {
    public var condition: String?
    /// active, met, impossible, cleared.
    public var status: String?
    public var turns: Int?
    public var lastReason: String?

    public init(condition: String?, status: String?, turns: Int? = nil, lastReason: String? = nil) {
      self.condition = condition
      self.status = status
      self.turns = turns
      self.lastReason = lastReason
    }
  }

  public struct Plan: Codable, Equatable, Sendable {
    public var title: String?
    public var path: String?
    /// Markdown.
    public var text: String?
    /// draft, approved.
    public var status: String?

    public init(title: String?, path: String? = nil, text: String?, status: String?) {
      self.title = title
      self.path = path
      self.text = text
      self.status = status
    }
  }

  public struct TaskItem: Codable, Equatable, Sendable, Identifiable {
    public var id: String
    public var title: String?
    /// pending, in_progress, completed.
    public var status: String?
    public var activeForm: String?

    public init(id: String, title: String?, status: String?, activeForm: String? = nil) {
      self.id = id
      self.title = title
      self.status = status
      self.activeForm = activeForm
    }
  }

  public struct Job: Codable, Equatable, Sendable, Identifiable {
    public var id: String
    /// agent, workflow, shell.
    public var kind: String?
    public var label: String?
    public var background: Bool?
    /// running, done, failed, stopped.
    public var status: String?

    public init(id: String, kind: String?, label: String?, background: Bool? = nil, status: String?) {
      self.id = id
      self.kind = kind
      self.label = label
      self.background = background
      self.status = status
    }
  }

  public struct File: Codable, Equatable, Sendable, Identifiable {
    public var path: String
    public var edits: Int?
    public var added: Int?
    public var removed: Int?
    public var id: String { path }

    public init(path: String, edits: Int? = nil, added: Int?, removed: Int?) {
      self.path = path
      self.edits = edits
      self.added = added
      self.removed = removed
    }
  }

  public struct HumanTask: Codable, Equatable, Sendable, Identifiable {
    public var id: String
    public var title: String?
    public var detail: String?
    /// pending, done, dropped.
    public var status: String?
    public var note: String?

    /// An ID `/done` can take as one word (the mod's are h1, h2, ...), so a
    /// tap never types anything else into the tab.
    public static func isTickable(_ id: String) -> Bool {
      !id.isEmpty && id.count <= 16 && id.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber) }
    }

    public init(id: String, title: String?, detail: String? = nil, status: String?, note: String? = nil) {
      self.id = id
      self.title = title
      self.detail = detail
      self.status = status
      self.note = note
    }
  }

  public struct Context: Codable, Equatable, Sendable {
    public var tokens: Int?
    public var window: Int?
    public var percent: Double?

    public init(tokens: Int?, window: Int?, percent: Double?) {
      self.tokens = tokens
      self.window = window
      self.percent = percent
    }
  }

  public var sessionId: String?
  public var cwd: String?
  public var goal: Goal?
  public var plan: Plan?
  public var tasks: [TaskItem]?
  public var jobs: [Job]?
  public var files: [File]?
  public var humans: [HumanTask]?
  public var context: Context?
  /// Milliseconds since 1970.
  public var updatedAt: Double?

  public init(
    sessionId: String? = nil,
    cwd: String? = nil,
    goal: Goal? = nil,
    plan: Plan? = nil,
    tasks: [TaskItem]? = nil,
    jobs: [Job]? = nil,
    files: [File]? = nil,
    humans: [HumanTask]? = nil,
    context: Context? = nil,
    updatedAt: Double? = nil
  ) {
    self.sessionId = sessionId
    self.cwd = cwd
    self.goal = goal
    self.plan = plan
    self.tasks = tasks
    self.jobs = jobs
    self.files = files
    self.humans = humans
    self.context = context
    self.updatedAt = updatedAt
  }

  /// Your move items still open, as the Mac panel lists them.
  public var openHumans: [HumanTask] { (humans ?? []).filter { $0.status == "pending" } }

  /// Jobs still running.
  public var runningJobs: [Job] { (jobs ?? []).filter { $0.status == "running" } }
}
