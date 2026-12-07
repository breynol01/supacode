import Foundation

/// Fork (LangGraph runs): what the LangSmith REST API returns about a traced
/// LangGraph run, as the native run viewer reads it. Decoding is lenient:
/// every field is optional, so a LangSmith response that adds, drops or
/// retypes a field still decodes.
public struct LangSmithProject: Codable, Equatable, Hashable, Sendable, Identifiable {
  public var id: String
  public var name: String
  /// The workspace, for LangSmith page URLs.
  public var tenantID: String?
  public var lastRunStartTime: Date?

  public init(id: String, name: String, tenantID: String? = nil, lastRunStartTime: Date? = nil) {
    self.id = id
    self.name = name
    self.tenantID = tenantID
    self.lastRunStartTime = lastRunStartTime
  }

  enum CodingKeys: String, CodingKey {
    case id, name
    case tenantID = "tenant_id"
    case lastRunStartTime = "last_run_start_time"
  }

  public init(from decoder: any Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    id = try container.decode(String.self, forKey: .id)
    name = (try? container.decode(String.self, forKey: .name)) ?? id
    tenantID = try? container.decode(String.self, forKey: .tenantID)
    lastRunStartTime = LangSmithDate.parse(try? container.decode(String.self, forKey: .lastRunStartTime))
  }

  public func encode(to encoder: any Encoder) throws {
    var container = encoder.container(keyedBy: CodingKeys.self)
    try container.encode(id, forKey: .id)
    try container.encode(name, forKey: .name)
    try container.encodeIfPresent(tenantID, forKey: .tenantID)
    try container.encodeIfPresent(lastRunStartTime.map(LangSmithDate.format), forKey: .lastRunStartTime)
  }
}

/// A run's status as LangSmith reports it. Unknown values keep their raw string.
public struct LangSmithRunStatus: RawRepresentable, Codable, Hashable, Sendable {
  public var rawValue: String
  public init(rawValue: String) { self.rawValue = rawValue }

  public static let pending = Self(rawValue: "pending")
  public static let running = Self(rawValue: "running")
  public static let success = Self(rawValue: "success")
  public static let error = Self(rawValue: "error")
  public static let interrupted = Self(rawValue: "interrupted")

  /// Still running: LangSmith marks a started, unfinished run `pending`.
  public var isLive: Bool { self == .pending || self == .running }

  public init(from decoder: any Decoder) throws {
    rawValue = try decoder.singleValueContainer().decode(String.self)
  }

  public func encode(to encoder: any Encoder) throws {
    var container = encoder.singleValueContainer()
    try container.encode(rawValue)
  }
}

/// The metadata keys the viewer reads. LangGraph writes the `langgraph_*`
/// keys on every node run; the agents add the `lg_*` keys (lgsmith contract
/// v1) and LangSmith's own `ls_*` keys on LLM runs.
public struct LangSmithRunMetadata: Codable, Equatable, Hashable, Sendable {
  public var langgraphNode: String?
  public var langgraphStep: Int?
  public var langgraphCheckpointNamespace: String?
  public var graphName: String?
  public var graphHash: String?
  public var lgvizRunID: String?
  public var modelName: String?
  public var effort: String?
  public var fallback: Bool?
  public var issueKey: String?
  public var threadID: String?
  /// lgsmith: the GitHub repo (`owner/name`) and branch the run works on.
  public var repo: String?
  public var branch: String?

  public init(
    langgraphNode: String? = nil,
    langgraphStep: Int? = nil,
    langgraphCheckpointNamespace: String? = nil,
    graphName: String? = nil,
    graphHash: String? = nil,
    lgvizRunID: String? = nil,
    modelName: String? = nil,
    effort: String? = nil,
    fallback: Bool? = nil,
    issueKey: String? = nil,
    threadID: String? = nil,
    repo: String? = nil,
    branch: String? = nil
  ) {
    self.langgraphNode = langgraphNode
    self.langgraphStep = langgraphStep
    self.langgraphCheckpointNamespace = langgraphCheckpointNamespace
    self.graphName = graphName
    self.graphHash = graphHash
    self.lgvizRunID = lgvizRunID
    self.modelName = modelName
    self.effort = effort
    self.fallback = fallback
    self.issueKey = issueKey
    self.threadID = threadID
    self.repo = repo
    self.branch = branch
  }

  enum CodingKeys: String, CodingKey {
    case langgraphNode = "langgraph_node"
    case langgraphStep = "langgraph_step"
    case langgraphCheckpointNamespace = "langgraph_checkpoint_ns"
    case graphName = "lg_graph_name"
    case graphHash = "lg_graph_hash"
    case lgvizRunID = "lgviz_run_id"
    case modelName = "ls_model_name"
    case effort = "lg_effort"
    case fallback = "lg_fallback"
    case issueKey = "issue_key"
    case threadID = "thread_id"
    case repo = "lg_repo"
    case branch = "lg_branch"
  }

  public init(from decoder: any Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    func string(_ key: CodingKeys) -> String? {
      if let value = try? container.decode(String.self, forKey: key) { return value }
      if let value = try? container.decode(Int.self, forKey: key) { return String(value) }
      return nil
    }
    langgraphNode = string(.langgraphNode)
    langgraphStep = (try? container.decode(Int.self, forKey: .langgraphStep)) ?? string(.langgraphStep).flatMap(Int.init)
    langgraphCheckpointNamespace = string(.langgraphCheckpointNamespace)
    graphName = string(.graphName)
    graphHash = string(.graphHash)
    lgvizRunID = string(.lgvizRunID)
    modelName = string(.modelName)
    effort = string(.effort)
    fallback = try? container.decode(Bool.self, forKey: .fallback)
    issueKey = string(.issueKey)
    threadID = string(.threadID)
    repo = string(.repo)
    branch = string(.branch)
  }
}

/// One LangSmith run (a graph, a node, a router, an LLM call).
public struct LangSmithRun: Codable, Equatable, Hashable, Sendable, Identifiable {
  public var id: String
  public var traceID: String?
  public var projectID: String?
  public var name: String
  public var runType: String?
  public var status: LangSmithRunStatus?
  public var startTime: Date?
  public var endTime: Date?
  /// Ancestors, root first, closest parent last.
  public var parentRunIDs: [String]
  public var metadata: LangSmithRunMetadata
  public var totalTokens: Int?
  public var totalCost: Double?
  public var errorPreview: String?
  public var shareURL: String?

  public init(
    id: String,
    traceID: String? = nil,
    projectID: String? = nil,
    name: String,
    runType: String? = "chain",
    status: LangSmithRunStatus? = nil,
    startTime: Date? = nil,
    endTime: Date? = nil,
    parentRunIDs: [String] = [],
    metadata: LangSmithRunMetadata = LangSmithRunMetadata(),
    totalTokens: Int? = nil,
    totalCost: Double? = nil,
    errorPreview: String? = nil,
    shareURL: String? = nil
  ) {
    self.id = id
    self.traceID = traceID
    self.projectID = projectID
    self.name = name
    self.runType = runType
    self.status = status
    self.startTime = startTime
    self.endTime = endTime
    self.parentRunIDs = parentRunIDs
    self.metadata = metadata
    self.totalTokens = totalTokens
    self.totalCost = totalCost
    self.errorPreview = errorPreview
    self.shareURL = shareURL
  }

  public var isRoot: Bool { parentRunIDs.isEmpty }
  public var isLive: Bool { status?.isLive ?? (endTime == nil) }
  public var isLLM: Bool { runType?.lowercased() == "llm" }

  enum CodingKeys: String, CodingKey {
    case id, name, status, metadata
    case traceID = "trace_id"
    case projectID = "project_id"
    case sessionID = "session_id"
    case runType = "run_type"
    case startTime = "start_time"
    case endTime = "end_time"
    case parentRunIDs = "parent_run_ids"
    case totalTokens = "total_tokens"
    case totalCost = "total_cost"
    case errorPreview = "error_preview"
    case error
    case shareURL = "share_url"
  }

  public init(from decoder: any Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    id = try container.decode(String.self, forKey: .id)
    traceID = try? container.decode(String.self, forKey: .traceID)
    projectID = (try? container.decode(String.self, forKey: .projectID))
      ?? (try? container.decode(String.self, forKey: .sessionID))
    name = (try? container.decode(String.self, forKey: .name)) ?? ""
    runType = try? container.decode(String.self, forKey: .runType)
    status = try? container.decode(LangSmithRunStatus.self, forKey: .status)
    startTime = LangSmithDate.parse(try? container.decode(String.self, forKey: .startTime))
    endTime = LangSmithDate.parse(try? container.decode(String.self, forKey: .endTime))
    parentRunIDs = (try? container.decode([String].self, forKey: .parentRunIDs)) ?? []
    metadata = (try? container.decode(LangSmithRunMetadata.self, forKey: .metadata)) ?? LangSmithRunMetadata()
    totalTokens = (try? container.decode(Int.self, forKey: .totalTokens))
      ?? (try? container.decode(Double.self, forKey: .totalTokens)).map { Int($0) }
    totalCost = (try? container.decode(Double.self, forKey: .totalCost))
      ?? (try? container.decode(String.self, forKey: .totalCost)).flatMap(Double.init)
    errorPreview = (try? container.decode(String.self, forKey: .errorPreview))
      ?? (try? container.decode(String.self, forKey: .error))
    shareURL = try? container.decode(String.self, forKey: .shareURL)
  }

  public func encode(to encoder: any Encoder) throws {
    var container = encoder.container(keyedBy: CodingKeys.self)
    try container.encode(id, forKey: .id)
    try container.encodeIfPresent(traceID, forKey: .traceID)
    try container.encodeIfPresent(projectID, forKey: .projectID)
    try container.encode(name, forKey: .name)
    try container.encodeIfPresent(runType, forKey: .runType)
    try container.encodeIfPresent(status, forKey: .status)
    try container.encodeIfPresent(startTime.map(LangSmithDate.format), forKey: .startTime)
    try container.encodeIfPresent(endTime.map(LangSmithDate.format), forKey: .endTime)
    try container.encode(parentRunIDs, forKey: .parentRunIDs)
    try container.encode(metadata, forKey: .metadata)
    try container.encodeIfPresent(totalTokens, forKey: .totalTokens)
    try container.encodeIfPresent(totalCost, forKey: .totalCost)
    try container.encodeIfPresent(errorPreview, forKey: .errorPreview)
    try container.encodeIfPresent(shareURL, forKey: .shareURL)
  }
}

/// A graph's static shape: LangGraph's `get_graph(xray=1).to_json()`, slimmed
/// by the emitter to names and edges (lgsmith contract v1).
public struct LangGraphTopology: Codable, Equatable, Hashable, Sendable {
  public struct Node: Codable, Equatable, Hashable, Sendable {
    public var id: String
    public var name: String

    public init(id: String, name: String? = nil) {
      self.id = id
      self.name = name ?? id
    }

    enum CodingKeys: String, CodingKey { case id, name }

    public init(from decoder: any Decoder) throws {
      let container = try decoder.container(keyedBy: CodingKeys.self)
      id = try container.decode(String.self, forKey: .id)
      name = (try? container.decode(String.self, forKey: .name)) ?? id
    }
  }

  public struct Edge: Codable, Equatable, Hashable, Sendable {
    public var source: String
    public var target: String
    public var conditional: Bool

    public init(source: String, target: String, conditional: Bool = false) {
      self.source = source
      self.target = target
      self.conditional = conditional
    }

    enum CodingKeys: String, CodingKey { case source, target, conditional }

    public init(from decoder: any Decoder) throws {
      let container = try decoder.container(keyedBy: CodingKeys.self)
      source = try container.decode(String.self, forKey: .source)
      target = try container.decode(String.self, forKey: .target)
      conditional = (try? container.decode(Bool.self, forKey: .conditional)) ?? false
    }
  }

  public var nodes: [Node]
  public var edges: [Edge]

  public init(nodes: [Node], edges: [Edge]) {
    self.nodes = nodes
    self.edges = edges
  }
}

/// LangSmith timestamps carry microseconds and sometimes no zone suffix
/// (`2026-12-07T09:42:17.084394Z`, `2026-12-07T09:42:17.084394`). Foundation's
/// ISO 8601 parsers only take milliseconds, so the fraction is cut to three
/// digits and a missing zone means UTC.
public enum LangSmithDate {
  public static func parse(_ string: String?) -> Date? {
    guard var string, !string.isEmpty else { return nil }
    if let tIndex = string.firstIndex(of: "T") {
      let time = string[tIndex...]
      let hasZone = time.contains("Z") || time.contains("+") || time.dropFirst(1).contains("-")
      if !hasZone { string += "Z" }
    }
    if let dot = string.firstIndex(of: ".") {
      var end = string.index(after: dot)
      while end < string.endIndex, string[end].isNumber { end = string.index(after: end) }
      let digits = string[string.index(after: dot)..<end]
      let millis = String(digits.prefix(3)).padding(toLength: 3, withPad: "0", startingAt: 0)
      string = String(string[..<dot]) + "." + millis + String(string[end...])
    }
    if let date = try? Date(string, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: true)) {
      return date
    }
    return try? Date(string, strategy: Date.ISO8601FormatStyle())
  }

  public static func format(_ date: Date) -> String {
    date.formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true))
  }
}
