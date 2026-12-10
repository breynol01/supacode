import ComposableArchitecture
import Foundation
import SupacodeFeatures
import SupacodeRemoteKit
import Testing

/// Fork (LangGraph runs): built into the macOS and iOS test bundles, so the
/// Mac inspector pane and Supacode Remote map and poll runs the same way.
@MainActor
struct LangGraphRunsTests {
  struct Unreachable: Error {}

  /// A LangSmith `traces/{id}/runs` response, in the exact shape the API returns
  /// (synthetic ids and names): four nodes, three routers, one LLM call.
  nonisolated static let traceFixture = #"""
  {"items": [{"id": "0190d000-0000-7000-8000-000000000001", "name": "post_comment", "run_type": "chain", "start_time": "2026-01-15T20:14:50.168784Z", "end_time": "2026-01-15T20:14:50.280591Z", "status": "success", "parent_run_ids": ["0190d000-0000-7000-8000-000000000002"], "metadata": {"issue_key": "DEMO-1", "langgraph_checkpoint_ns": "post_comment:0190d000-0000-7000-8000-000000000003", "langgraph_node": "post_comment", "langgraph_path": ["__pregel_pull", "post_comment"], "langgraph_step": 4, "langgraph_triggers": ["branch:to:post_comment"], "ls_integration": "langgraph", "ls_run_depth": 1, "track": "triage"}}, {"id": "0190d000-0000-7000-8000-000000000004", "name": "_route_after_intake", "run_type": "chain", "start_time": "2026-01-15T20:14:50.166128Z", "end_time": "2026-01-15T20:14:50.166896Z", "status": "success", "parent_run_ids": ["0190d000-0000-7000-8000-000000000002", "0190d000-0000-7000-8000-000000000005"], "metadata": {"issue_key": "DEMO-1", "langgraph_checkpoint_ns": "intake:0190d000-0000-7000-8000-000000000006", "langgraph_node": "intake", "langgraph_path": ["__pregel_pull", "intake"], "langgraph_step": 3, "langgraph_triggers": ["branch:to:intake"], "ls_integration": "langgraph", "ls_run_depth": 2, "track": "triage"}}, {"id": "0190d000-0000-7000-8000-000000000005", "name": "intake", "run_type": "chain", "start_time": "2026-01-15T20:14:49.448886Z", "end_time": "2026-01-15T20:14:50.16721Z", "status": "success", "parent_run_ids": ["0190d000-0000-7000-8000-000000000002"], "metadata": {"issue_key": "DEMO-1", "langgraph_checkpoint_ns": "intake:0190d000-0000-7000-8000-000000000006", "langgraph_node": "intake", "langgraph_path": ["__pregel_pull", "intake"], "langgraph_step": 3, "langgraph_triggers": ["branch:to:intake"], "ls_integration": "langgraph", "ls_run_depth": 1, "track": "triage"}}, {"id": "0190d000-0000-7000-8000-000000000007", "name": "_route_after_classify", "run_type": "chain", "start_time": "2026-01-15T20:14:49.446605Z", "end_time": "2026-01-15T20:14:49.447226Z", "status": "success", "parent_run_ids": ["0190d000-0000-7000-8000-000000000002", "0190d000-0000-7000-8000-000000000008"], "metadata": {"issue_key": "DEMO-1", "langgraph_checkpoint_ns": "classify:0190d000-0000-7000-8000-000000000009", "langgraph_node": "classify", "langgraph_path": ["__pregel_pull", "classify"], "langgraph_step": 2, "langgraph_triggers": ["branch:to:classify"], "ls_integration": "langgraph", "ls_run_depth": 2, "track": "triage"}}, {"id": "0190d000-0000-7000-8000-00000000000a", "name": "claude:classify", "run_type": "llm", "start_time": "2026-01-15T20:14:41.558548Z", "end_time": "2026-01-15T20:14:45.551238Z", "status": "success", "parent_run_ids": ["0190d000-0000-7000-8000-000000000002", "0190d000-0000-7000-8000-000000000008"], "total_tokens": 11516, "total_cost": 0.0220402, "metadata": {"issue_key": "DEMO-1", "langgraph_checkpoint_ns": "classify:0190d000-0000-7000-8000-000000000009", "langgraph_node": "classify", "langgraph_path": ["__pregel_pull", "classify"], "langgraph_step": 2, "langgraph_triggers": ["branch:to:classify"], "ls_integration": "langgraph", "ls_method": "traceable", "ls_model_name": "claude-sonnet-5-5", "ls_provider": "anthropic", "ls_run_depth": 2, "track": "triage"}}, {"id": "0190d000-0000-7000-8000-000000000008", "name": "classify", "run_type": "chain", "start_time": "2026-01-15T20:14:41.555063Z", "end_time": "2026-01-15T20:14:49.447423Z", "status": "success", "parent_run_ids": ["0190d000-0000-7000-8000-000000000002"], "metadata": {"issue_key": "DEMO-1", "langgraph_checkpoint_ns": "classify:0190d000-0000-7000-8000-000000000009", "langgraph_node": "classify", "langgraph_path": ["__pregel_pull", "classify"], "langgraph_step": 2, "langgraph_triggers": ["branch:to:classify"], "ls_integration": "langgraph", "ls_run_depth": 1, "track": "triage"}}, {"id": "0190d000-0000-7000-8000-00000000000b", "name": "_route_after_fetch_ticket", "run_type": "chain", "start_time": "2026-01-15T20:14:41.551943Z", "end_time": "2026-01-15T20:14:41.553003Z", "status": "success", "parent_run_ids": ["0190d000-0000-7000-8000-000000000002", "0190d000-0000-7000-8000-00000000000c"], "metadata": {"issue_key": "DEMO-1", "langgraph_checkpoint_ns": "fetch_ticket:0190d000-0000-7000-8000-00000000000d", "langgraph_node": "fetch_ticket", "langgraph_path": ["__pregel_pull", "fetch_ticket"], "langgraph_step": 1, "langgraph_triggers": ["branch:to:fetch_ticket"], "ls_integration": "langgraph", "ls_run_depth": 2, "track": "triage"}}, {"id": "0190d000-0000-7000-8000-00000000000c", "name": "fetch_ticket", "run_type": "chain", "start_time": "2026-01-15T20:14:40.20099Z", "end_time": "2026-01-15T20:14:41.553394Z", "status": "success", "parent_run_ids": ["0190d000-0000-7000-8000-000000000002"], "metadata": {"issue_key": "DEMO-1", "langgraph_checkpoint_ns": "fetch_ticket:0190d000-0000-7000-8000-00000000000d", "langgraph_node": "fetch_ticket", "langgraph_path": ["__pregel_pull", "fetch_ticket"], "langgraph_step": 1, "langgraph_triggers": ["branch:to:fetch_ticket"], "ls_integration": "langgraph", "ls_run_depth": 1, "track": "triage"}}, {"id": "0190d000-0000-7000-8000-000000000002", "name": "triage:DEMO-1", "run_type": "chain", "start_time": "2026-01-15T20:14:40.184157Z", "end_time": "2026-01-15T20:14:50.29331Z", "status": "success", "parent_run_ids": [], "metadata": {"issue_key": "DEMO-1", "ls_integration": "langgraph", "ls_run_depth": 0, "track": "triage"}}]}
  """#

  nonisolated static func decodeTrace() throws -> [LangSmithRun] {
    struct Items: Decodable { var items: [LangSmithRun] }
    return try JSONDecoder().decode(Items.self, from: Data(traceFixture.utf8)).items
  }

  nonisolated static let t0 = Date(timeIntervalSince1970: 1_800_000_000)

  nonisolated static func run(
    _ id: String, node: String? = nil, name: String? = nil, type: String = "chain",
    status: LangSmithRunStatus = .success, start: TimeInterval, end: TimeInterval?, parents: [String] = ["root"],
    model: String? = nil, tokens: Int? = nil, hash: String? = nil
  ) -> LangSmithRun {
    LangSmithRun(
      id: id, traceID: "root", projectID: "p1", name: name ?? node ?? id, runType: type, status: status,
      startTime: t0.addingTimeInterval(start), endTime: end.map { t0.addingTimeInterval($0) }, parentRunIDs: parents,
      metadata: LangSmithRunMetadata(langgraphNode: node, graphHash: hash, modelName: model), totalTokens: tokens)
  }

  // MARK: - Decoding and mapping

  @Test func decodesATraceAndMapsNodesRoutersAndLLMCalls() throws {
    let runs = try Self.decodeTrace()
    #expect(runs.count == 9)
    let root = try #require(runs.first { $0.isRoot })
    #expect(root.name == "triage:DEMO-1")
    #expect(root.startTime != nil)
    let graph = RunGraph.build(root: root, runs: runs, topology: nil)
    // Routers (`_route_after_*`) and the LLM call are not nodes.
    #expect(graph.nodes.map(\.id) == ["fetch_ticket", "classify", "intake", "post_comment"])
    #expect(graph.nodes.allSatisfy { $0.state == .done })
    let classifier = try #require(graph.node("classify"))
    #expect(classifier.models == ["claude-sonnet-5-5"])
    #expect(classifier.tokens == 11516)
    #expect(graph.tokens == 11516)
    #expect(!graph.hasTopology)
    #expect(graph.layers == [["fetch_ticket"], ["classify"], ["intake"], ["post_comment"]])
  }

  @Test func topologyShowsUnreachedNodesLoopsAndTheRunningNode() {
    let topology = LangGraphTopology(
      nodes: ["__start__", "plan", "review_a", "review_b", "merge", "__end__"].map { .init(id: $0) },
      edges: [
        .init(source: "__start__", target: "plan"),
        .init(source: "plan", target: "review_a"), .init(source: "plan", target: "review_b"),
        .init(source: "review_a", target: "merge"), .init(source: "review_b", target: "merge"),
        .init(source: "merge", target: "plan", conditional: true),
        .init(source: "merge", target: "__end__", conditional: true),
      ])
    let root = Self.run("root", status: .pending, start: 0, end: nil, parents: [], hash: "h1")
    let runs = [
      root,
      Self.run("p1", node: "plan", start: 1, end: 3),
      Self.run("a1", node: "review_a", start: 3, end: 8),
      Self.run("llm", node: "review_a", name: "claude:review_a", type: "llm", start: 3, end: 7, model: "claude-opus-5-5", tokens: 40),
      Self.run("m1", node: "merge", start: 8, end: 9),
      Self.run("p2", node: "plan", status: .pending, start: 9, end: nil),
    ]
    let graph = RunGraph.build(root: root, runs: runs, topology: topology)
    #expect(graph.hasTopology)
    #expect(graph.isLive)
    #expect(graph.node("plan")?.state == .running)
    #expect(graph.node("plan")?.visits == 2)
    #expect(graph.node("plan")?.runningSince == Self.t0.addingTimeInterval(9))
    #expect(graph.node("plan")?.elapsed(now: Self.t0.addingTimeInterval(12)) == 5)
    #expect(graph.node("review_b")?.state == .notReached)
    #expect(graph.node("review_a")?.models == ["claude-opus-5-5"])
    #expect(graph.node("__end__")?.state == .notReached)
    #expect(graph.layers == [["__start__"], ["plan"], ["review_a", "review_b"], ["merge"], ["__end__"]])
    let loop = graph.edges.first { $0.source == "merge" && $0.target == "plan" }
    #expect(loop?.isBack == true)
    #expect(loop?.taken == true)
    #expect(graph.edges.first { $0.target == "review_b" }?.taken == false)
  }

  @Test func aFinishedRunEndsInterruptedOrFailedNodes() {
    let root = Self.run("root", status: .interrupted, start: 0, end: 5, parents: [])
    let runs = [root, Self.run("g", node: "gate_wait", status: .interrupted, start: 1, end: 2)]
    #expect(RunGraph.build(root: root, runs: runs, topology: nil).node("gate_wait")?.state == .interrupted)

    let failedRoot = Self.run("root", status: .error, start: 0, end: 5, parents: [])
    let failed = [failedRoot, Self.run("x", node: "decompose", status: .error, start: 1, end: 2)]
    #expect(RunGraph.build(root: failedRoot, runs: failed, topology: nil).node("decompose")?.state == .error)
  }

  @Test func subgraphNodesTakeXrayNames() {
    let root = Self.run("root", start: 0, end: 5, parents: [])
    var child = Self.run("c", node: "aggregator", start: 1, end: 2)
    child.metadata.langgraphCheckpointNamespace = "review:1f0a|aggregator:2b3c"
    let graph = RunGraph.build(root: root, runs: [root, child], topology: nil)
    #expect(graph.nodes.map(\.id) == ["review:aggregator"])
    #expect(graph.nodes.first?.label == "aggregator")
  }

  @Test func parsesLangSmithTimestamps() {
    #expect(LangSmithDate.parse("2026-12-07T09:42:17.084394Z") != nil)
    #expect(LangSmithDate.parse("2026-12-07T09:42:17.084394") == LangSmithDate.parse("2026-12-07T09:42:17.084Z"))
    #expect(LangSmithDate.parse("2026-12-07T09:42:17Z") != nil)
    #expect(LangSmithDate.parse("") == nil)
  }

  // MARK: - Reducer

  @Test func withoutAKeyTheFormShowsAndNothingPolls() async {
    let store = TestStore(initialState: LangGraphRunsFeature.State()) {
      LangGraphRunsFeature()
    } withDependencies: {
      $0.langSmithClient.hasAPIKey = { false }
    }
    await store.send(.task) {
      $0.hasAPIKey = false
      $0.showsKeyForm = true
    }
  }

  @Test func listsRunsFromActiveProjectsOnATimer() async {
    let clock = TestClock()
    let now = Self.t0
    let projects = [
      LangSmithProject(id: "p1", name: "demo-agent", lastRunStartTime: now.addingTimeInterval(-60)),
      LangSmithProject(id: "topo", name: "lg-topology", lastRunStartTime: now),
      LangSmithProject(id: "old", name: "old", lastRunStartTime: now.addingTimeInterval(-30 * 86_400)),
    ]
    let queried = LockIsolated<[[String]]>([])
    let runs = [Self.run("r1", start: -10, end: nil, parents: [])]
    let store = TestStore(initialState: LangGraphRunsFeature.State()) {
      LangGraphRunsFeature()
    } withDependencies: {
      $0.continuousClock = clock
      $0.date.now = now
      $0.langSmithClient.hasAPIKey = { true }
      $0.langSmithClient.projects = { projects }
      $0.langSmithClient.recentRoots = { ids, _, _ in
        queried.withValue { $0.append(ids) }
        return runs
      }
    }
    let task = await store.send(.task) { $0.hasAPIKey = true }
    await store.receive(\.listTick)
    await store.receive(\.listResponse.success) {
      $0.runsLoaded = true
      $0.projects = projects
      $0.runs = runs
    }
    await clock.advance(by: LangGraphRunsFeature.listInterval)
    await store.receive(\.listTick)
    await store.receive(\.listResponse.success)
    #expect(queried.value == [["p1"], ["p1"]])
    await task.cancel()
  }

  @Test func aWorktreeScopeAsksOnlyForItsRepoAndBranch() async {
    var initial = LangGraphRunsFeature.State()
    initial.hasAPIKey = true
    initial.projects = [LangSmithProject(id: "p1", name: "demo-agent", lastRunStartTime: Self.t0)]
    initial.runs = [Self.run("other", start: -10, end: nil, parents: [])]
    initial.runsLoaded = true
    let filters = LockIsolated<[[String: String]]>([])
    let mine = [Self.run("mine", start: -5, end: nil, parents: [])]
    let store = TestStore(initialState: initial) {
      LangGraphRunsFeature()
    } withDependencies: {
      $0.date.now = Self.t0
      $0.langSmithClient.recentRoots = { _, _, filter in
        filters.withValue { $0.append(filter) }
        return mine
      }
    }
    await store.send(.scopeChanged(.init(repo: "Demo/Agent", branch: "feature-x"))) {
      $0.worktreeScope = .init(repo: "demo/agent", branch: "feature-x")
      $0.runs = []
      $0.runsLoaded = false
    }
    await store.receive(\.listTick)
    await store.receive(\.listResponse.success) {
      $0.runsLoaded = true
      $0.runs = mine
    }
    await store.send(.scopeLevelChanged(.repo)) {
      $0.scopeLevel = .repo
      $0.runs = []
      $0.runsLoaded = false
    }
    await store.receive(\.listTick)
    await store.receive(\.listResponse.success) {
      $0.runsLoaded = true
      $0.runs = mine
    }
    // The same scope again changes nothing.
    await store.send(.scopeChanged(.init(repo: "demo/agent", branch: "feature-x")))
    #expect(
      filters.value == [
        ["lg_repo": "demo/agent", "lg_branch": "feature-x"],
        ["lg_repo": "demo/agent"],
      ])
  }

  @Test func aNewWorktreeClosesTheOpenRun() async {
    var initial = LangGraphRunsFeature.State()
    initial.selection = .init(traceID: "root", projectID: "p1", title: "root")
    let store = TestStore(initialState: initial) {
      LangGraphRunsFeature()
    }
    store.exhaustivity = .off(showSkippedAssertions: false)
    await store.send(.scopeChanged(.init(repo: "demo/agent", branch: nil)))
    await store.receive(\.closeRun)
    #expect(store.state.selection == nil)
  }

  @Test func metadataFilterIsOneV2KeyValuePairAndTheRestIsCheckedOnTheRuns() {
    #expect(LangSmithClient.metadataFilter([:]) == nil)
    #expect(
      LangSmithClient.metadataFilter(["lg_repo": "demo/agent", "lg_branch": "x"])
        == #"and(eq(metadata_key, "lg_repo"), eq(metadata_value, "demo/agent"))"#)
    let tagged = LangSmithRun(
      id: "r", name: "loop", metadata: LangSmithRunMetadata(repo: "Demo/Agent", branch: "x"))
    #expect(LangSmithClient.matches(tagged, ["lg_repo": "demo/agent", "lg_branch": "x"]))
    #expect(!LangSmithClient.matches(tagged, ["lg_repo": "demo/agent", "lg_branch": "main"]))
    #expect(!LangSmithClient.matches(LangSmithRun(id: "u", name: "old"), ["lg_repo": "demo/agent"]))
  }

  @Test func pollsALiveRunUntilItEndsAndCachesTheTopology() async {
    let clock = TestClock()
    let finished = LockIsolated(false)
    let topologyCalls = LockIsolated(0)
    let topology = LangGraphTopology(
      nodes: ["__start__", "work", "__end__"].map { .init(id: $0) },
      edges: [.init(source: "__start__", target: "work"), .init(source: "work", target: "__end__")])
    let store = TestStore(initialState: LangGraphRunsFeature.State()) {
      LangGraphRunsFeature()
    } withDependencies: {
      $0.continuousClock = clock
      $0.langSmithClient.traceRuns = { _, _ in
        let done = finished.value
        return [
          Self.run("root", status: done ? .success : .pending, start: 0, end: done ? 9 : nil, parents: [], hash: "h1"),
          Self.run("w", node: "work", status: done ? .success : .pending, start: 1, end: done ? 8 : nil, hash: "h1"),
        ]
      }
      $0.langSmithClient.topology = { hash in
        topologyCalls.withValue { $0 += 1 }
        return hash == "h1" ? topology : nil
      }
    }
    store.exhaustivity = .off(showSkippedAssertions: false)
    await store.send(.runTapped(Self.run("root", start: 0, end: nil, parents: []))) {
      $0.selection = .init(traceID: "root", projectID: "p1", title: "root")
    }
    let polling = await store.send(.traceTask)
    await store.receive(\.tracePoll)
    await store.receive(\.traceResponse)
    #expect(store.state.graph?.node("work")?.state == .running)
    #expect(store.state.topologies["h1"] == topology)

    finished.setValue(true)
    await clock.advance(by: LangGraphRunsFeature.traceInterval)
    await store.receive(\.tracePoll)
    await store.receive(\.traceResponse)
    #expect(store.state.graph?.node("work")?.state == .done)
    #expect(store.state.graph?.node("__end__")?.state == .done)
    #expect(topologyCalls.value == 1)

    // Ended: the timer stops, so advancing brings no more polls.
    await clock.advance(by: .seconds(10))
    await polling.finish()
  }

  @Test func openingARunByIDWaitsForLangSmithThenSelectsIt() async {
    let found = LockIsolated<LangSmithRun?>(nil)
    var initial = LangGraphRunsFeature.State()
    initial.hasAPIKey = true
    initial.projects = [LangSmithProject(id: "p1", name: "demo-agent")]
    let store = TestStore(initialState: initial) {
      LangGraphRunsFeature()
    } withDependencies: {
      $0.date.now = Self.t0
      $0.langSmithClient.findRoot = { id, ids in
        #expect(id == "20261207T0945Z-x")
        #expect(ids == ["p1"])
        return found.value
      }
      $0.langSmithClient.recentRoots = { _, _, _ in [] }
    }
    await store.send(.open(lgvizRunID: "20261207T0945Z-x")) { $0.pendingLgvizRunID = "20261207T0945Z-x" }
    await store.receive(\.rootFound)
    found.setValue(Self.run("root", start: 0, end: nil, parents: []))
    await store.send(.listTick)
    await store.receive(\.listResponse.success) { $0.runsLoaded = true }
    await store.receive(\.rootFound) {
      $0.pendingLgvizRunID = nil
      $0.selection = .init(traceID: "root", projectID: "p1", title: "root")
    }
  }

  @Test func aRejectedKeyIsNotKept() async {
    let saved = LockIsolated<[String?]>([])
    var initial = LangGraphRunsFeature.State()
    initial.keyDraft = "lsv2_bad"
    let store = TestStore(initialState: initial) {
      LangGraphRunsFeature()
    } withDependencies: {
      $0.langSmithClient.saveAPIKey = { key in saved.withValue { $0.append(key) } }
      $0.langSmithClient.projects = { throw LangSmithError.unauthorized }
    }
    await store.send(.saveKeyTapped) { $0.isSavingKey = true }
    await store.receive(\.keySaved.failure) {
      $0.isSavingKey = false
      $0.keyError = LangSmithError.unauthorized.errorDescription
    }
    #expect(saved.value == ["lsv2_bad", nil])
  }

  @Test func runURLUsesTheSDKShape() {
    let url = LangSmithClient.runURL(tenantID: "t", projectID: "p", runID: "r", traceID: "tr")
    #expect(url?.absoluteString == "https://smith.langchain.com/o/t/projects/p/p/r/r?poll=true&trace_id=tr")
  }

  // MARK: - Live (opt-in)

  /// Runs only with `LANGSMITH_API_KEY` set (`TEST_RUNNER_LANGSMITH_API_KEY` under
  /// xcodebuild): the real client lists runs, maps every recent trace (old ones
  /// without topology too) and, with `LANGSMITH_LGVIZ_RUN_ID`, finds that run.
  @Test(.enabled(if: ProcessInfo.processInfo.environment["LANGSMITH_API_KEY"] != nil))
  func liveWorkspaceListsAndMapsRuns() async throws {
    let environment = ProcessInfo.processInfo.environment
    let key = environment["LANGSMITH_API_KEY"]
    let client = LangSmithClient.live(apiKey: { key })
    let projects = try await client.projects()
    #expect(!projects.isEmpty)
    var state = LangGraphRunsFeature.State()
    state.projects = projects
    let projectIDs = state.listedProjectIDs(now: Date())
    try #require(!projectIDs.isEmpty, "no project ran in the last 14 days")
    let roots = try await client.recentRoots(projectIDs, Date().addingTimeInterval(-3 * 86_400), [:])
    // The worktree filter must be one LangSmith's v2 query accepts (it answers 400 otherwise).
    let scoped = try await client.recentRoots(
      projectIDs, Date().addingTimeInterval(-3 * 86_400), ["lg_repo": "breynol01/harness", "lg_branch": "main"])
    #expect(scoped.allSatisfy { $0.metadata.repo == "breynol01/harness" && $0.metadata.branch == "main" })
    // harness tags every run with its repo and branch now, so a busy day lists at least one.
    if environment["LANGSMITH_EXPECT_SCOPED"] != nil { #expect(!scoped.isEmpty) }
    for root in roots.prefix(8) {
      let runs = try await client.traceRuns(root.projectID ?? "", root.traceID ?? root.id)
      let topology = try await root.metadata.graphHash.asyncMap { try await client.topology($0) } ?? nil
      let graph = RunGraph.build(root: root, runs: runs, topology: topology)
      #expect(!graph.nodes.isEmpty || runs.count <= 1, "\(root.name) drew no nodes")
      if root.metadata.graphHash != nil { #expect(graph.hasTopology, "\(root.name): no registered topology") }
    }
    if let lgviz = environment["LANGSMITH_LGVIZ_RUN_ID"] {
      let found = try await client.findRoot(lgviz, projectIDs)
      #expect(found?.metadata.lgvizRunID == lgviz)
    }
  }
}

extension Optional {
  fileprivate func asyncMap<T>(_ transform: (Wrapped) async throws -> T) async rethrows -> T? {
    guard let self else { return nil }
    return try await transform(self)
  }
}
