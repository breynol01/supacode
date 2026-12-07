import Dependencies
import Foundation
import Security
import SupacodeRemoteKit

/// Fork (LangGraph runs): read-only access to LangSmith, where every agent
/// already traces its LangGraph runs. Both apps talk to LangSmith directly
/// over HTTPS with the same live value, so the phone needs no Mac to show a
/// run. The API key lives in this device's Keychain.
public struct LangSmithClient: Sendable {
  public var hasAPIKey: @Sendable () -> Bool
  /// Stores the key (nil forgets it).
  public var saveAPIKey: @Sendable (_ key: String?) throws -> Void
  public var projects: @Sendable () async throws -> [LangSmithProject]
  /// Root runs of `projectIDs` started since `since`, newest first, whose
  /// metadata has every key and value of `metadata` (empty: no filter).
  public var recentRoots:
    @Sendable (_ projectIDs: [String], _ since: Date, _ metadata: [String: String]) async throws -> [LangSmithRun]
  /// Every run of a trace, in start order.
  public var traceRuns: @Sendable (_ projectID: String, _ traceID: String) async throws -> [LangSmithRun]
  /// The topology an agent registered for a graph version (lgsmith contract v1), or nil.
  public var topology: @Sendable (_ graphHash: String) async throws -> LangGraphTopology?
  /// The root run whose metadata carries this lgviz run id (the id an agent prints at launch).
  public var findRoot: @Sendable (_ lgvizRunID: String, _ projectIDs: [String]) async throws -> LangSmithRun?

  public init(
    hasAPIKey: @escaping @Sendable () -> Bool,
    saveAPIKey: @escaping @Sendable (_ key: String?) throws -> Void,
    projects: @escaping @Sendable () async throws -> [LangSmithProject],
    recentRoots:
      @escaping @Sendable (_ projectIDs: [String], _ since: Date, _ metadata: [String: String]) async throws ->
      [LangSmithRun],
    traceRuns: @escaping @Sendable (_ projectID: String, _ traceID: String) async throws -> [LangSmithRun],
    topology: @escaping @Sendable (_ graphHash: String) async throws -> LangGraphTopology?,
    findRoot: @escaping @Sendable (_ lgvizRunID: String, _ projectIDs: [String]) async throws -> LangSmithRun?
  ) {
    self.hasAPIKey = hasAPIKey
    self.saveAPIKey = saveAPIKey
    self.projects = projects
    self.recentRoots = recentRoots
    self.traceRuns = traceRuns
    self.topology = topology
    self.findRoot = findRoot
  }

  /// A run-query filter LangSmith's v2 API accepts: one `metadata_key` /
  /// `metadata_value` pair (v2 rejects `has(metadata, …)`). With several
  /// pairs, LangSmith filters on `lg_repo` and `recentRoots` checks the rest
  /// on the runs that come back. It matches finished runs only.
  public static func metadataFilter(_ metadata: [String: String]) -> String? {
    let key = metadata["lg_repo"] != nil ? "lg_repo" : metadata.keys.sorted().first
    guard let key, let value = metadata[key] else { return nil }
    return "and(eq(metadata_key, \"\(LangSmithAPI.escape(key))\"), eq(metadata_value, \"\(LangSmithAPI.escape(value))\"))"
  }

  /// Whether a run's metadata carries every pair (the lgsmith keys the filter knows).
  public static func matches(_ run: LangSmithRun, _ metadata: [String: String]) -> Bool {
    metadata.allSatisfy { key, value in
      switch key {
      case "lg_repo": run.metadata.repo?.lowercased() == value.lowercased()
      case "lg_branch": run.metadata.branch == value
      default: true
      }
    }
  }

  /// The LangSmith project agents register graph topologies in.
  public static let topologyProject = "lg-topology"

  /// LangSmith's own page for a run (the Python SDK's `get_run_url` shape).
  public static func runURL(tenantID: String?, projectID: String?, runID: String, traceID: String?) -> URL? {
    guard let tenantID, let projectID else { return nil }
    var components = URLComponents(string: "https://smith.langchain.com/o/\(tenantID)/projects/p/\(projectID)/r/\(runID)")
    components?.queryItems = [URLQueryItem(name: "poll", value: "true")]
      + (traceID.map { [URLQueryItem(name: "trace_id", value: $0)] } ?? [])
    return components?.url
  }
}

public enum LangSmithError: LocalizedError, Equatable {
  case noAPIKey
  case unauthorized
  case http(status: Int, detail: String)

  public var errorDescription: String? {
    switch self {
    case .noAPIKey: "Add a LangSmith API key to see runs."
    case .unauthorized: "LangSmith rejected the API key. Check it in settings."
    case .http(let status, let detail): "LangSmith answered \(status): \(detail)"
    }
  }
}

extension LangSmithClient: DependencyKey {
  public static let liveValue = live(apiKey: { LangSmithKeychain.read() })

  /// The REST client with the key from `apiKey`; the live value reads the Keychain.
  public static func live(apiKey: @escaping @Sendable () -> String?) -> LangSmithClient {
    let api = LangSmithAPI(apiKey: apiKey)
    return LangSmithClient(
      hasAPIKey: { apiKey() != nil },
      saveAPIKey: { key in try LangSmithKeychain.write(key) },
      projects: { try await api.projects() },
      recentRoots: { try await api.recentRoots(projectIDs: $0, since: $1, metadata: $2) },
      traceRuns: { try await api.traceRuns(projectID: $0, traceID: $1) },
      topology: { try await api.topology(hash: $0) },
      findRoot: { try await api.findRoot(lgvizRunID: $0, projectIDs: $1) }
    )
  }
}

extension LangSmithClient: TestDependencyKey {
  public static let testValue = LangSmithClient(
    hasAPIKey: unimplemented("LangSmithClient.hasAPIKey", placeholder: false),
    saveAPIKey: unimplemented("LangSmithClient.saveAPIKey"),
    projects: unimplemented("LangSmithClient.projects", placeholder: []),
    recentRoots: unimplemented("LangSmithClient.recentRoots", placeholder: []),
    traceRuns: unimplemented("LangSmithClient.traceRuns", placeholder: []),
    topology: unimplemented("LangSmithClient.topology", placeholder: nil),
    findRoot: unimplemented("LangSmithClient.findRoot", placeholder: nil)
  )

  public static let previewValue = LangSmithClient(
    hasAPIKey: { true },
    saveAPIKey: { _ in },
    projects: { [] },
    recentRoots: { _, _, _ in [] },
    traceRuns: { _, _ in [] },
    topology: { _ in nil },
    findRoot: { _, _ in nil }
  )
}

extension DependencyValues {
  public var langSmithClient: LangSmithClient {
    get { self[LangSmithClient.self] }
    set { self[LangSmithClient.self] = newValue }
  }
}

/// The LangSmith REST calls. Endpoints verified against a live workspace
/// 2026-12-07: `x-api-key` alone authenticates; v2 run queries are live.
struct LangSmithAPI: Sendable {
  let apiKey: @Sendable () -> String?

  static let base = URL(string: "https://api.smith.langchain.com")!
  static let runSelects = [
    "ID", "TRACE_ID", "PROJECT_ID", "NAME", "RUN_TYPE", "STATUS", "START_TIME", "END_TIME",
    "PARENT_RUN_IDS", "METADATA", "TOTAL_TOKENS", "TOTAL_COST", "ERROR_PREVIEW", "SHARE_URL",
  ]

  struct Items: Decodable {
    var items: [LangSmithRun]?
    var runs: [LangSmithRun]?
    var all: [LangSmithRun] { items ?? runs ?? [] }
  }

  /// Every project, from the cursor-paged v2 sessions endpoint (v1 is deprecated).
  func projects() async throws -> [LangSmithProject] {
    struct Page: Decodable {
      var items: [LangSmithProject]
      var nextCursor: String?
      enum CodingKeys: String, CodingKey {
        case items
        case nextCursor = "next_cursor"
      }
    }
    var projects: [LangSmithProject] = []
    var cursor: String?
    for _ in 0..<20 {
      var components = URLComponents(url: Self.base.appending(path: "api/v2/sessions"), resolvingAgainstBaseURL: false)!
      components.queryItems =
        [URLQueryItem(name: "limit", value: "100")] + (cursor.map { [URLQueryItem(name: "cursor", value: $0)] } ?? [])
      let page = try await get(components.url!, as: Page.self)
      projects += page.items
      guard let next = page.nextCursor, !next.isEmpty else { break }
      cursor = next
    }
    return projects
  }

  /// Recent graph roots. With metadata, LangSmith only indexes a run's metadata
  /// once it ends, so finished runs come from a metadata filter and in-flight
  /// runs from a status filter; both are checked against the metadata here.
  func recentRoots(projectIDs: [String], since: Date, metadata: [String: String]) async throws -> [LangSmithRun] {
    guard !projectIDs.isEmpty else { return [] }
    let filters: [String?] =
      metadata.isEmpty ? [nil] : [LangSmithClient.metadataFilter(metadata), #"eq(status, "pending")"#]
    var byID: [String: LangSmithRun] = [:]
    for filter in filters {
      var body: [String: Any] = [
        "project_ids": projectIDs,
        "is_root": true,
        "run_type": "CHAIN",
        "page_size": 100,
        "min_start_time": LangSmithDate.format(since),
        "selects": Self.runSelects,
      ]
      if let filter { body["filter"] = filter }
      for run in try await post("api/v2/runs/query", body: body, as: Items.self).all
      where !Self.internalRootNames.contains(run.name) && LangSmithClient.matches(run, metadata) {
        byID[run.id] = run
      }
    }
    return byID.values.sorted { ($0.startTime ?? .distantPast) > ($1.startTime ?? .distantPast) }
  }

  func traceRuns(projectID: String, traceID: String) async throws -> [LangSmithRun] {
    var components = URLComponents(
      url: Self.base.appending(path: "api/v2/traces/\(traceID)/runs"), resolvingAgainstBaseURL: false)!
    components.queryItems = [URLQueryItem(name: "project_id", value: projectID)]
      + Self.runSelects.map { URLQueryItem(name: "selects", value: $0) }
    return try await get(components.url!, as: Items.self).all
  }

  func topology(hash: String) async throws -> LangGraphTopology? {
    let projects = try await projects()
    guard let project = projects.first(where: { $0.name == LangSmithClient.topologyProject }) else { return nil }
    let body: [String: Any] = [
      "project_ids": [project.id],
      "is_root": true,
      "page_size": 1,
      // Agents register a topology once per process start, which can be weeks back.
      "min_start_time": LangSmithDate.format(Date().addingTimeInterval(-400 * 86_400)),
      "filter": "and(eq(metadata_key, \"lg_graph_hash\"), eq(metadata_value, \"\(Self.escape(hash))\"))",
      "selects": ["ID", "OUTPUTS"],
    ]
    struct Topologies: Decodable {
      struct Run: Decodable {
        struct Outputs: Decodable { var graph: LangGraphTopology? }
        var outputs: Outputs?
      }
      var items: [Run]?
      var runs: [Run]?
    }
    let response = try await post("api/v2/runs/query", body: body, as: Topologies.self)
    return (response.items ?? response.runs ?? []).lazy.compactMap { $0.outputs?.graph }.first
  }

  func findRoot(lgvizRunID: String, projectIDs: [String]) async throws -> LangSmithRun? {
    guard !projectIDs.isEmpty else { return nil }
    let body: [String: Any] = [
      "project_ids": projectIDs,
      "is_root": true,
      "page_size": 1,
      "min_start_time": LangSmithDate.format(Date().addingTimeInterval(-14 * 86_400)),
      "filter": "and(eq(metadata_key, \"lgviz_run_id\"), eq(metadata_value, \"\(Self.escape(lgvizRunID))\"))",
      "selects": Self.runSelects,
    ]
    return try await post("api/v2/runs/query", body: body, as: Items.self).all.first
  }

  /// Roots LangGraph traces for its own bookkeeping (`update_state`), not graph runs.
  static let internalRootNames: Set<String> = ["LangGraphUpdateState"]

  static func escape(_ value: String) -> String {
    value.replacing("\\", with: "\\\\").replacing("\"", with: "\\\"")
  }

  private func request(_ url: URL) throws -> URLRequest {
    guard let key = apiKey() else { throw LangSmithError.noAPIKey }
    var request = URLRequest(url: url, timeoutInterval: 20)
    request.setValue(key, forHTTPHeaderField: "x-api-key")
    request.setValue("application/json", forHTTPHeaderField: "accept")
    return request
  }

  private func get<T: Decodable>(_ url: URL, as type: T.Type) async throws -> T {
    try await send(try request(url), as: type)
  }

  private func post<T: Decodable>(_ path: String, body: [String: Any], as type: T.Type) async throws -> T {
    var request = try request(Self.base.appending(path: path))
    request.httpMethod = "POST"
    request.setValue("application/json", forHTTPHeaderField: "content-type")
    request.httpBody = try JSONSerialization.data(withJSONObject: body)
    return try await send(request, as: type)
  }

  private func send<T: Decodable>(_ request: URLRequest, as type: T.Type) async throws -> T {
    let (data, response) = try await URLSession.shared.data(for: request)
    let status = (response as? HTTPURLResponse)?.statusCode ?? 0
    switch status {
    case 200..<300:
      return try JSONDecoder().decode(T.self, from: data)
    case 401, 403:
      throw LangSmithError.unauthorized
    default:
      let detail = String(decoding: data.prefix(300), as: UTF8.self)
      throw LangSmithError.http(status: status, detail: detail)
    }
  }
}

/// The API key in this device's Keychain (a generic password, this device only).
enum LangSmithKeychain {
  static let service = "app.supabit.supacode.langsmith"
  static let account = "api-key"

  static var baseQuery: [String: Any] {
    [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: service,
      kSecAttrAccount as String: account,
    ]
  }

  /// The key as last read or written. The pane polls every two seconds, so
  /// reading the Keychain once per process, not once per request, matters.
  private static let cached = LockIsolated<String??>(nil)

  static func read() -> String? {
    if let cached = cached.value { return cached }
    let key = readKeychain()
    cached.setValue(key)
    return key
  }

  private static func readKeychain() -> String? {
    var query = baseQuery
    query[kSecReturnData as String] = true
    query[kSecMatchLimit as String] = kSecMatchLimitOne
    var item: CFTypeRef?
    guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess, let data = item as? Data else {
      return nil
    }
    let key = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    return key.isEmpty ? nil : key
  }

  struct KeychainError: LocalizedError {
    var status: OSStatus
    var errorDescription: String? { "Keychain error \(status)." }
  }

  static func write(_ key: String?) throws {
    cached.setValue(nil)
    SecItemDelete(baseQuery as CFDictionary)
    guard let key = key?.trimmingCharacters(in: .whitespacesAndNewlines), !key.isEmpty else { return }
    var attributes = baseQuery
    attributes[kSecValueData as String] = Data(key.utf8)
    attributes[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
    attributes[kSecAttrLabel as String] = "Supacode LangSmith API key"
    let status = SecItemAdd(attributes as CFDictionary, nil)
    guard status == errSecSuccess else { throw KeychainError(status: status) }
  }
}
