import Foundation

/// Fork (LangGraph runs): one LangGraph run as the viewer draws it: the
/// graph's nodes and edges with where the run is, built from a LangSmith
/// trace (the executed path) and the graph's topology (its static shape).
/// Pure values, so the Mac and the phone draw the same thing and tests can
/// check it without a network.
public struct RunGraph: Equatable, Sendable {
  public enum NodeState: String, Equatable, Sendable {
    /// In the topology, not reached (yet).
    case notReached
    case running
    case done
    case error
    /// Parked on a human gate (LangGraph `interrupt`).
    case interrupted
  }

  public struct Node: Equatable, Sendable, Identifiable {
    public var id: String
    public var label: String
    public var state: NodeState
    /// Times the node ran (loops).
    public var visits: Int
    /// Summed time in node across finished visits.
    public var duration: TimeInterval
    /// Start of the visit still running.
    public var runningSince: Date?
    /// Distinct models its LLM calls ran on, in call order.
    public var models: [String]
    public var usedFallback: Bool
    public var effort: String?
    public var tokens: Int
    public var cost: Double
    public var error: String?
    /// The latest visit's LangSmith run, for "Open in LangSmith".
    public var lastRunID: String?
    /// `__start__` and `__end__`.
    public var isTerminal: Bool

    public init(
      id: String,
      label: String? = nil,
      state: NodeState = .notReached,
      visits: Int = 0,
      duration: TimeInterval = 0,
      runningSince: Date? = nil,
      models: [String] = [],
      usedFallback: Bool = false,
      effort: String? = nil,
      tokens: Int = 0,
      cost: Double = 0,
      error: String? = nil,
      lastRunID: String? = nil,
      isTerminal: Bool? = nil
    ) {
      self.id = id
      self.label = label ?? RunGraph.label(for: id)
      self.state = state
      self.visits = visits
      self.duration = duration
      self.runningSince = runningSince
      self.models = models
      self.usedFallback = usedFallback
      self.effort = effort
      self.tokens = tokens
      self.cost = cost
      self.error = error
      self.lastRunID = lastRunID
      self.isTerminal = isTerminal ?? RunGraph.terminalIDs.contains(id)
    }

    /// Time in node, counting a running visit up to `now`.
    public func elapsed(now: Date) -> TimeInterval {
      duration + (runningSince.map { max(0, now.timeIntervalSince($0)) } ?? 0)
    }
  }

  public struct Edge: Equatable, Hashable, Sendable {
    public var source: String
    public var target: String
    public var conditional: Bool
    /// The run went this way.
    public var taken: Bool
    /// Points back up the graph (a loop).
    public var isBack: Bool

    public init(source: String, target: String, conditional: Bool = false, taken: Bool = false, isBack: Bool = false) {
      self.source = source
      self.target = target
      self.conditional = conditional
      self.taken = taken
      self.isBack = isBack
    }
  }

  public var traceID: String
  public var projectID: String?
  public var name: String
  public var status: LangSmithRunStatus?
  public var startTime: Date?
  public var endTime: Date?
  public var nodes: [Node]
  public var edges: [Edge]
  /// Nodes by layer, top to bottom, ordered within each layer.
  public var layers: [[String]]
  /// False when the trace carries no topology: the graph is the executed path.
  public var hasTopology: Bool
  public var tokens: Int
  public var cost: Double
  public var shareURL: String?

  public var isLive: Bool { status?.isLive ?? (endTime == nil) }

  public func node(_ id: String) -> Node? { nodes.first { $0.id == id } }

  public static let start = "__start__"
  public static let end = "__end__"
  static let terminalIDs: Set<String> = [start, end]

  /// `ticket_intake` → `ticket intake`; a subgraph node keeps its last segment.
  public static func label(for id: String) -> String {
    switch id {
    case start: "start"
    case end: "end"
    default: (id.split(separator: ":").last.map(String.init) ?? id).replacing("_", with: " ")
    }
  }
}

extension RunGraph {
  /// Builds the graph for `root`'s trace from its runs and, when the agent
  /// registered one, its topology. Without topology, the nodes are the ones
  /// that ran, in the order they first started.
  public static func build(root: LangSmithRun, runs: [LangSmithRun], topology: LangGraphTopology?) -> RunGraph {
    let ordered = runs.filter { $0.id != root.id }.sorted { ($0.startTime ?? .distantPast) < ($1.startTime ?? .distantPast) }

    // Node visits: a run named after the node it runs in. Routers
    // (`_route_after_x`) and helpers carry the node's name in metadata but
    // their own run name, so they are not visits.
    var visitsByNode: [String: [LangSmithRun]] = [:]
    var firstSeen: [String] = []
    for run in ordered where !run.isLLM {
      guard let node = run.metadata.langgraphNode, run.name == node else { continue }
      let id = nodeID(node: node, namespace: run.metadata.langgraphCheckpointNamespace)
      if visitsByNode[id] == nil { firstSeen.append(id) }
      visitsByNode[id, default: []].append(run)
    }
    var llmByNode: [String: [LangSmithRun]] = [:]
    for run in ordered where run.isLLM {
      guard let node = run.metadata.langgraphNode else { continue }
      llmByNode[nodeID(node: node, namespace: run.metadata.langgraphCheckpointNamespace), default: []].append(run)
    }

    // The node list: the topology's, plus any node that ran but isn't in it
    // (a graph changed since it registered), so nothing that ran is hidden.
    var nodeIDs: [String]
    var topologyEdges: [LangGraphTopology.Edge]
    if let topology, !topology.nodes.isEmpty {
      nodeIDs = topology.nodes.map(\.id)
      for id in firstSeen where !nodeIDs.contains(id) { nodeIDs.append(id) }
      topologyEdges = topology.edges
    } else {
      nodeIDs = firstSeen
      topologyEdges = zip(firstSeen, firstSeen.dropFirst()).map { LangGraphTopology.Edge(source: $0, target: $1) }
    }
    let labels = Dictionary(
      (topology?.nodes ?? []).map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })

    let rootLive = root.isLive
    var nodes: [Node] = nodeIDs.map { id in
      var node = Node(id: id, label: labels[id].flatMap { $0 == id ? nil : label(for: $0) })
      let visits = visitsByNode[id] ?? []
      node.visits = visits.count
      for visit in visits {
        if visit.isLive, rootLive, let start = visit.startTime {
          node.runningSince = start
        } else if let start = visit.startTime, let end = visit.endTime {
          node.duration += max(0, end.timeIntervalSince(start))
        }
      }
      if let last = visits.last {
        node.lastRunID = last.id
        node.state =
          if visits.contains(where: { $0.isLive && rootLive }) { .running }
          else if last.status == .error { .error }
          else if last.status == .interrupted || (last.isLive && !rootLive && root.status == .interrupted) { .interrupted }
          else if last.isLive && !rootLive { root.status == .error ? .error : .done }
          else { .done }
        node.error = visits.reversed().lazy.compactMap(\.errorPreview).first
      }
      for call in llmByNode[id] ?? [] {
        if let model = call.metadata.modelName, !node.models.contains(model) { node.models.append(model) }
        if call.metadata.fallback == true { node.usedFallback = true }
        if let effort = call.metadata.effort { node.effort = effort }
        node.tokens += call.totalTokens ?? 0
        node.cost += call.totalCost ?? 0
      }
      return node
    }
    // The graph's terminals light up with the run.
    if let index = nodes.firstIndex(where: { $0.id == start }) {
      nodes[index].state = .done
    }
    if let index = nodes.firstIndex(where: { $0.id == end }), !rootLive, root.status == .success {
      nodes[index].state = .done
    }

    let visited = Set(nodes.filter { $0.visits > 0 || $0.state == .done }.map(\.id))
    let layout = RunGraphLayout(nodes: nodeIDs, edges: topologyEdges.map { ($0.source, $0.target) })
    let edges = topologyEdges.map { edge in
      Edge(
        source: edge.source,
        target: edge.target,
        conditional: edge.conditional,
        taken: visited.contains(edge.source) && visited.contains(edge.target),
        isBack: layout.backEdges.contains(RunGraphLayout.key(edge.source, edge.target))
      )
    }
    let llmCalls = ordered.filter(\.isLLM)
    return RunGraph(
      traceID: root.traceID ?? root.id,
      projectID: root.projectID,
      name: root.name,
      status: root.status,
      startTime: root.startTime,
      endTime: root.endTime,
      nodes: nodes,
      edges: edges,
      layers: layout.layers,
      hasTopology: topology?.nodes.isEmpty == false,
      tokens: llmCalls.isEmpty ? (root.totalTokens ?? 0) : llmCalls.reduce(0) { $0 + ($1.totalTokens ?? 0) },
      cost: llmCalls.isEmpty ? (root.totalCost ?? 0) : llmCalls.reduce(0) { $0 + ($1.totalCost ?? 0) },
      shareURL: root.shareURL
    )
  }

  /// A node inside a subgraph is named like `get_graph(xray=1)` names it:
  /// the namespace's graph names, then the node (`review:aggregator`).
  /// LangGraph's checkpoint namespace is `parent:<task id>|child:<task id>`;
  /// its last segment is the node itself.
  static func nodeID(node: String, namespace: String?) -> String {
    guard let namespace, namespace.contains("|") else { return node }
    let parents = namespace.split(separator: "|").dropLast().map { segment in
      segment.split(separator: ":").first.map(String.init) ?? String(segment)
    }
    return (parents + [node]).joined(separator: ":")
  }
}

/// Sugiyama-lite, ported from the graph-view mod (`hooks/layout.mjs`) so the
/// native view keeps the shape the terminal view drew: loop edges found by
/// reachability become back edges, nodes rank by longest path from the start,
/// and a few barycenter sweeps order each layer.
public struct RunGraphLayout: Equatable, Sendable {
  public var layers: [[String]]
  public var backEdges: Set<String>

  static func key(_ source: String, _ target: String) -> String { "\(source)\u{1F}\(target)" }

  public init(nodes: [String], edges: [(String, String)]) {
    let known = Set(nodes)
    let edges = edges.filter { known.contains($0.0) && known.contains($0.1) }
    var out: [String: [String]] = Dictionary(uniqueKeysWithValues: nodes.map { ($0, []) })
    var indegree: [String: Int] = Dictionary(uniqueKeysWithValues: nodes.map { ($0, 0) })
    for (source, target) in edges {
      out[source, default: []].append(target)
      indegree[target, default: 0] += 1
    }

    func bfs(_ roots: [String]) -> [String: Int] {
      var distance = Dictionary(uniqueKeysWithValues: roots.map { ($0, 0) })
      var queue = roots
      var head = 0
      while head < queue.count {
        let node = queue[head]
        head += 1
        for next in out[node] ?? [] where distance[next] == nil {
          distance[next] = (distance[node] ?? 0) + 1
          queue.append(next)
        }
      }
      return distance
    }

    let roots = known.contains(RunGraph.start) ? [RunGraph.start] : nodes.filter { indegree[$0] == 0 }
    let distance = bfs(roots.isEmpty ? Array(nodes.prefix(1)) : roots)
    let depth = { (node: String) in distance[node] ?? Int.max }
    let reach = Dictionary(uniqueKeysWithValues: nodes.map { ($0, bfs([$0])) })
    var back = Set<String>()
    for (source, target) in edges where reach[target]?[source] != nil && depth(target) <= depth(source) {
      back.insert(Self.key(source, target))
    }
    backEdges = back

    var predecessors: [String: [String]] = Dictionary(uniqueKeysWithValues: nodes.map { ($0, []) })
    for (source, target) in edges where source != target && !back.contains(Self.key(source, target)) {
      predecessors[target, default: []].append(source)
    }
    var rank: [String: Int] = [:]
    func rankOf(_ node: String, _ seen: inout Set<String>) -> Int {
      if let known = rank[node] { return known }
      if seen.contains(node) { return 0 }
      seen.insert(node)
      let preds = predecessors[node] ?? []
      let value = preds.isEmpty ? 0 : preds.map { rankOf($0, &seen) + 1 }.max() ?? 0
      rank[node] = value
      return value
    }
    for node in nodes {
      var seen = Set<String>()
      _ = rankOf(node, &seen)
    }
    // __end__ sits alone on the last layer.
    if known.contains(RunGraph.end) {
      let others = nodes.filter { $0 != RunGraph.end }.compactMap { rank[$0] }
      if let deepest = others.max(), deepest >= (rank[RunGraph.end] ?? 0) {
        rank[RunGraph.end] = deepest + 1
      }
    }

    let layerCount = (rank.values.max() ?? -1) + 1
    var layers: [[String]] = Array(repeating: [], count: max(0, layerCount))
    for node in nodes { layers[rank[node] ?? 0].append(node) }

    // Barycenter sweeps between adjacent layers.
    var up: [String: [String]] = [:]
    var down: [String: [String]] = [:]
    for (source, target) in edges where !back.contains(Self.key(source, target)) && rank[target] == (rank[source] ?? 0) + 1 {
      up[target, default: []].append(source)
      down[source, default: []].append(target)
    }
    func positions() -> [String: Double] {
      var result: [String: Double] = [:]
      for layer in layers {
        for (index, node) in layer.enumerated() {
          result[node] = Double(index) / Double(max(1, layer.count - 1))
        }
      }
      return result
    }
    for sweep in 0..<6 {
      let downward = sweep.isMultiple(of: 2)
      var position = positions()
      let sequence = downward ? Array(layers.indices) : layers.indices.reversed()
      for index in sequence {
        let neighbours = downward ? up : down
        let key = { (node: String) -> Double in
          let xs = (neighbours[node] ?? []).compactMap { position[$0] }
          return xs.isEmpty ? (position[node] ?? 0) : xs.reduce(0, +) / Double(xs.count)
        }
        let original = layers[index]
        layers[index] = original.enumerated()
          .sorted { lhs, rhs in
            let (a, b) = (key(lhs.element), key(rhs.element))
            return a == b ? lhs.offset < rhs.offset : a < b
          }
          .map(\.element)
        for (offset, node) in layers[index].enumerated() {
          position[node] = Double(offset) / Double(max(1, layers[index].count - 1))
        }
      }
    }
    self.layers = layers
  }
}
