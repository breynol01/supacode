import ComposableArchitecture
import Foundation
import SupacodeRemoteKit

/// Fork (LangGraph runs): the native LangGraph run viewer, shared by the Mac
/// inspector pane and Supacode Remote. It lists recent runs from every
/// LangSmith project the key can read, and draws one run's graph live: the
/// topology the agent registered (lgsmith contract v1) with where the run is,
/// polled every two seconds until the run ends.
@Reducer
public struct LangGraphRunsFeature {
  @ObservableState
  public struct State: Equatable {
    /// Nil until the Keychain was checked.
    public var hasAPIKey: Bool?
    public var projects: [LangSmithProject] = []
    public var runs: [LangSmithRun] = []
    public var runsLoaded = false
    public var listError: String?

    public var selection: Selection?
    public var graph: RunGraph?
    public var traceError: String?
    public var selectedNodeID: String?
    /// A run asked for by its lgviz id (`supacode inspector show langgraph --run`)
    /// that LangSmith hasn't shown yet: a dispatch names its id before its first trace lands.
    public var pendingLgvizRunID: String?

    /// Topologies by graph hash. A graph version never changes, so this never expires.
    public var topologies: [String: LangGraphTopology] = [:]
    /// Hashes LangSmith had no topology for, so they aren't asked again every poll.
    public var missingTopologies: Set<String> = []

    /// The repo and branch the list is limited to (the Mac pane's worktree);
    /// nil lists every run (Supacode Remote).
    public var worktreeScope: Scope?
    public var scopeLevel: ScopeLevel = .worktree

    public var keyDraft = ""
    public var keyError: String?
    public var isSavingKey = false
    public var showsKeyForm = false

    public init() {}

    public struct Selection: Equatable, Sendable {
      public var traceID: String
      public var projectID: String
      public var title: String

      public init(traceID: String, projectID: String, title: String) {
        self.traceID = traceID
        self.projectID = projectID
        self.title = title
      }
    }

    /// The run metadata the list asks LangSmith for (lgsmith `lg_repo` / `lg_branch`).
    public var metadataFilter: [String: String] {
      guard let scope = worktreeScope else { return [:] }
      var filter = ["lg_repo": scope.repo]
      if scopeLevel == .worktree, let branch = scope.branch { filter["lg_branch"] = branch }
      return filter
    }

    public var selectedNode: RunGraph.Node? { selectedNodeID.flatMap { graph?.node($0) } }

    /// Projects whose runs the list shows: not the topology registry, and active in the last two weeks.
    public func listedProjectIDs(now: Date) -> [String] {
      projects
        .filter { $0.name != LangSmithClient.topologyProject }
        .filter { $0.lastRunStartTime.map { now.timeIntervalSince($0) < LangGraphRunsFeature.projectWindow } ?? true }
        .map(\.id)
    }

    public func project(_ id: String?) -> LangSmithProject? { projects.first { $0.id == id } }

    /// LangSmith's page for the selected node's latest run, or for the whole run.
    public func langSmithURL(nodeID: String?) -> URL? {
      guard let graph else { return nil }
      let runID = nodeID.flatMap { graph.node($0)?.lastRunID } ?? graph.traceID
      if nodeID == nil, let share = graph.shareURL.flatMap(URL.init(string:)) { return share }
      return LangSmithClient.runURL(
        tenantID: project(graph.projectID)?.tenantID, projectID: graph.projectID, runID: runID, traceID: graph.traceID)
    }
  }

  /// A worktree's GitHub repo (`owner/name`, lowercase) and branch.
  public struct Scope: Equatable, Sendable {
    public var repo: String
    public var branch: String?

    public init(repo: String, branch: String?) {
      self.repo = repo.lowercased()
      self.branch = branch
    }
  }

  public enum ScopeLevel: String, CaseIterable, Equatable, Sendable {
    case worktree
    case repo
  }

  public struct Listing: Equatable, Sendable {
    public var projects: [LangSmithProject]
    public var runs: [LangSmithRun]

    public init(projects: [LangSmithProject], runs: [LangSmithRun]) {
      self.projects = projects
      self.runs = runs
    }
  }

  public struct TraceLoad: Equatable, Sendable {
    public var graph: RunGraph
    public var graphHash: String?
    /// Set when this load asked LangSmith for the hash's topology.
    public var fetchedTopology: LangGraphTopology??

    public init(graph: RunGraph, graphHash: String?, fetchedTopology: LangGraphTopology?? = nil) {
      self.graph = graph
      self.graphHash = graphHash
      self.fetchedTopology = fetchedTopology
    }
  }

  public enum Action {
    case task
    case listTick
    case listResponse(Result<Listing, any Error>)
    case runTapped(LangSmithRun)
    case open(lgvizRunID: String)
    case rootFound(lgvizRunID: String, Result<LangSmithRun?, any Error>)
    case traceTask
    case tracePoll
    case traceResponse(traceID: String, Result<TraceLoad, any Error>)
    case closeRun
    case nodeTapped(String?)
    case keyFormShown(Bool)
    case keyDraftChanged(String)
    case saveKeyTapped
    case keySaved(Result<[LangSmithProject], any Error>)
    case forgetKeyTapped
    /// The Mac pane's worktree changed (nil: no GitHub repo, list everything).
    case scopeChanged(Scope?)
    case scopeLevelChanged(ScopeLevel)
  }

  @Dependency(\.langSmithClient) var client
  @Dependency(\.continuousClock) var clock
  @Dependency(\.date.now) var now

  public static let listInterval: Duration = .seconds(10)
  public static let traceInterval: Duration = .seconds(2)
  /// The list shows runs started in the last three days.
  public static let listWindow: TimeInterval = 3 * 86_400
  public static let projectWindow: TimeInterval = 14 * 86_400

  enum CancelID: Hashable {
    case listing
    case listFetch
    case tracePolling
    case traceFetch
    case findRoot
  }

  public init() {}

  public var body: some ReducerOf<Self> {
    Reduce { state, action in
      switch action {
      case .task:
        let hasKey = client.hasAPIKey()
        state.hasAPIKey = hasKey
        guard hasKey else {
          state.showsKeyForm = true
          return .none
        }
        return .run { [clock] send in
          await send(.listTick)
          for await _ in clock.timer(interval: Self.listInterval) {
            await send(.listTick)
          }
        }
        .cancellable(id: CancelID.listing, cancelInFlight: true)

      case .listTick:
        guard state.hasAPIKey == true else { return .none }
        let since = now.addingTimeInterval(-Self.listWindow)
        let known = state.projects
        let checkedAt = now
        let filter = state.metadataFilter
        return .run { [client] send in
          await send(
            .listResponse(
              Result {
                // Projects change rarely; refetch only until the first answer.
                let projects = known.isEmpty ? try await client.projects() : known
                let ids = State.listed(projects, now: checkedAt)
                return Listing(projects: projects, runs: try await client.recentRoots(ids, since, filter))
              }))
        }
        .cancellable(id: CancelID.listFetch, cancelInFlight: true)

      case .listResponse(.success(let listing)):
        state.runsLoaded = true
        state.listError = nil
        if state.projects != listing.projects { state.projects = listing.projects }
        if state.runs != listing.runs { state.runs = listing.runs }
        // A run asked for by id: look again until LangSmith has it.
        if let pending = state.pendingLgvizRunID { return findRoot(pending, state: state) }
        return .none

      case .listResponse(.failure(let error)):
        state.runsLoaded = true
        state.listError = error.localizedDescription
        if (error as? LangSmithError) == .unauthorized { state.showsKeyForm = true }
        return .none

      case .runTapped(let run):
        return select(run, state: &state)

      case .open(let lgvizRunID):
        state.pendingLgvizRunID = lgvizRunID
        if let run = state.runs.first(where: { $0.metadata.lgvizRunID == lgvizRunID }) {
          state.pendingLgvizRunID = nil
          return select(run, state: &state)
        }
        guard state.hasAPIKey == true, !state.projects.isEmpty else { return .none }
        return findRoot(lgvizRunID, state: state)

      case .rootFound(let lgvizRunID, .success(let run?)):
        guard state.pendingLgvizRunID == lgvizRunID else { return .none }
        state.pendingLgvizRunID = nil
        return select(run, state: &state)

      case .rootFound(_, .success(nil)), .rootFound(_, .failure):
        // Not traced yet (or a dropped request): the next list tick looks again.
        return .none

      case .traceTask:
        guard state.selection != nil else { return .none }
        return .run { [clock] send in
          await send(.tracePoll)
          for await _ in clock.timer(interval: Self.traceInterval) {
            await send(.tracePoll)
          }
        }
        .cancellable(id: CancelID.tracePolling, cancelInFlight: true)

      case .tracePoll:
        guard let selection = state.selection else { return .none }
        let topologies = state.topologies
        let missing = state.missingTopologies
        return .run { [client] send in
          await send(
            .traceResponse(
              traceID: selection.traceID,
              Result {
                try await Self.loadTrace(selection, topologies: topologies, missing: missing, client: client)
              }))
        }
        .cancellable(id: CancelID.traceFetch, cancelInFlight: true)

      case .traceResponse(let traceID, .success(let load)):
        guard state.selection?.traceID == traceID else { return .none }
        state.traceError = nil
        if let hash = load.graphHash, let fetched = load.fetchedTopology {
          if let topology = fetched {
            state.topologies[hash] = topology
          } else {
            state.missingTopologies.insert(hash)
          }
        }
        if state.graph != load.graph { state.graph = load.graph }
        // A finished run doesn't change: stop polling it.
        return load.graph.isLive ? .none : .cancel(id: CancelID.tracePolling)

      case .traceResponse(let traceID, .failure(let error)):
        guard state.selection?.traceID == traceID else { return .none }
        // Keep the last graph on screen; a dropped poll shouldn't blank it.
        state.traceError = error.localizedDescription
        return .none

      case .closeRun:
        state.selection = nil
        state.graph = nil
        state.traceError = nil
        state.selectedNodeID = nil
        return .merge(.cancel(id: CancelID.tracePolling), .cancel(id: CancelID.traceFetch))

      case .nodeTapped(let id):
        state.selectedNodeID = id
        return .none

      case .keyFormShown(let shown):
        state.showsKeyForm = shown
        if !shown { state.keyError = nil }
        return .none

      case .keyDraftChanged(let draft):
        state.keyDraft = draft
        return .none

      case .saveKeyTapped:
        let key = state.keyDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty, !state.isSavingKey else { return .none }
        state.isSavingKey = true
        state.keyError = nil
        return .run { [client] send in
          await send(
            .keySaved(
              Result {
                try client.saveAPIKey(key)
                // A projects call proves the key before the form closes.
                do {
                  return try await client.projects()
                } catch {
                  try? client.saveAPIKey(nil)
                  throw error
                }
              }))
        }

      case .keySaved(.success(let projects)):
        state.isSavingKey = false
        state.hasAPIKey = true
        state.keyDraft = ""
        state.showsKeyForm = false
        state.projects = projects
        state.listError = nil
        return .send(.task)

      case .keySaved(.failure(let error)):
        state.isSavingKey = false
        state.keyError = error.localizedDescription
        return .none

      case .scopeChanged(let scope):
        guard scope != state.worktreeScope else { return .none }
        state.worktreeScope = scope
        return relist(state: &state)

      case .scopeLevelChanged(let level):
        guard level != state.scopeLevel else { return .none }
        state.scopeLevel = level
        return relist(state: &state)

      case .forgetKeyTapped:
        try? client.saveAPIKey(nil)
        state = State()
        state.hasAPIKey = false
        state.showsKeyForm = true
        return .merge(
          .cancel(id: CancelID.listing), .cancel(id: CancelID.listFetch),
          .cancel(id: CancelID.tracePolling), .cancel(id: CancelID.traceFetch))
      }
    }
  }

  /// Drops the list for a new scope and asks again; an open run of the old scope closes.
  private func relist(state: inout State) -> Effect<Action> {
    state.runs = []
    state.runsLoaded = false
    state.listError = nil
    let close: Effect<Action> = state.selection != nil && state.pendingLgvizRunID == nil ? .send(.closeRun) : .none
    guard state.hasAPIKey == true else { return close }
    return .merge(close, .send(.listTick))
  }

  private func select(_ run: LangSmithRun, state: inout State) -> Effect<Action> {
    guard let projectID = run.projectID else { return .none }
    let traceID = run.traceID ?? run.id
    guard state.selection?.traceID != traceID else { return .none }
    state.selection = State.Selection(traceID: traceID, projectID: projectID, title: run.name)
    state.graph = nil
    state.traceError = nil
    state.selectedNodeID = nil
    // The view's `.task(id:)` on the selection starts polling.
    return .cancel(id: CancelID.tracePolling)
  }

  private func findRoot(_ lgvizRunID: String, state: State) -> Effect<Action> {
    let ids = state.listedProjectIDs(now: now)
    return .run { [client] send in
      await send(.rootFound(lgvizRunID: lgvizRunID, Result { try await client.findRoot(lgvizRunID, ids) }))
    }
    .cancellable(id: CancelID.findRoot, cancelInFlight: true)
  }

  static func loadTrace(
    _ selection: State.Selection,
    topologies: [String: LangGraphTopology],
    missing: Set<String>,
    client: LangSmithClient
  ) async throws -> TraceLoad {
    let runs = try await client.traceRuns(selection.projectID, selection.traceID)
    let root =
      runs.first { $0.id == selection.traceID } ?? runs.first(where: \.isRoot)
      ?? LangSmithRun(id: selection.traceID, traceID: selection.traceID, projectID: selection.projectID, name: selection.title)
    var root2 = root
    if root2.projectID == nil { root2.projectID = selection.projectID }
    let hash = root.metadata.graphHash ?? runs.lazy.compactMap(\.metadata.graphHash).first
    var fetched: LangGraphTopology??
    var topology = hash.flatMap { topologies[$0] }
    if let hash, topology == nil, !missing.contains(hash) {
      // A failed lookup draws the executed path this time and retries next poll.
      if let result = try? await client.topology(hash) {
        topology = result
        fetched = .some(result)
      } else {
        fetched = nil
      }
    }
    return TraceLoad(graph: RunGraph.build(root: root2, runs: runs, topology: topology), graphHash: hash, fetchedTopology: fetched)
  }
}

extension LangGraphRunsFeature.State {
  static func listed(_ projects: [LangSmithProject], now: Date) -> [String] {
    var state = Self()
    state.projects = projects
    return state.listedProjectIDs(now: now)
  }
}
