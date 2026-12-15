import CoreGraphics
import ForceSimulation
import Observation
import SupacodeRemoteKit

/// Fork (LangGraph runs): where each node of a run graph sits, from Grape's
/// force simulation. A layout settles at once (no animation) from a layered
/// seed, so the graph still reads top to bottom. It moves again only while a
/// node is dragged: the dragged node follows the pointer, the rest settle
/// around it, and then everything stops. A dropped node stays where it lands.
@MainActor
@Observable
public final class RunGraphForceLayout {
  /// Node centers in model space (origin near the graph's middle).
  public private(set) var positions: [String: CGPoint] = [:]
  /// Bumped on each simulation step, for views that redraw on movement.
  public private(set) var frame = 0

  @ObservationIgnored private var simulation: Simulation<SIMD2<Double>, SealedForce2D>?
  @ObservationIgnored private var index: [String: Int] = [:]
  @ObservationIgnored private var ids: [String] = []
  @ObservationIgnored private var pinned: [String: SIMD2<Double>] = [:]
  @ObservationIgnored private var shape: Shape?

  /// Spacing, in points, between layers and between nodes in a layer.
  public struct Metrics: Equatable, Sendable {
    public var nodeSize: CGSize
    public var layerGap: Double
    public init(nodeSize: CGSize, layerGap: Double) {
      self.nodeSize = nodeSize
      self.layerGap = layerGap
    }
  }

  /// What a layout is built from; a new shape rebuilds it, a status change doesn't.
  struct Shape: Equatable {
    var nodes: [String]
    var edges: [RunGraph.Edge.Key]
    var layers: [[String]]
    var metrics: Metrics
  }

  public init() {}

  nonisolated deinit {}

  /// Builds and settles a layout for `graph`, unless its nodes, edges and
  /// metrics are what the current layout was built from.
  /// Lays the graph out again when its shape changed. Returns whether it did.
  @discardableResult
  public func update(for graph: RunGraph, metrics: Metrics) -> Bool {
    let shape = Shape(
      nodes: graph.nodes.map(\.id), edges: graph.edges.map(\.key), layers: graph.layers, metrics: metrics)
    guard shape != self.shape else { return false }
    self.shape = shape
    pinned = [:]
    ids = shape.nodes
    index = Dictionary(uniqueKeysWithValues: ids.enumerated().map { ($1, $0) })
    let seed = Self.seed(layers: shape.layers, ids: ids, metrics: metrics)
    let layerOf = Self.layerIndex(shape.layers)
    let links = shape.edges.compactMap { key -> EdgeID<Int>? in
      guard let source = index[key.source], let target = index[key.target], source != target else { return nil }
      return EdgeID(source: source, target: target)
    }
    let radius = hypot(metrics.nodeSize.width, metrics.nodeSize.height) / 2
    let ids = self.ids
    let force = SealedForce2D {
      Kinetics2D.ManyBodyForce(strength: -radius * 6)
      Kinetics2D.LinkForce(stiffness: .constant(0.4), originalLength: .constant(metrics.layerGap + radius * 0.4))
      Kinetics2D.CollideForce(radius: .constant(radius * 0.8), strength: 0.9)
      // Keep the flow top to bottom: each node is drawn toward its layer's row.
      Kinetics2D.PositionForce(
        direction: .y,
        targetOnDirection: .varied { Double(layerOf[ids[$0]] ?? 0) * metrics.layerGap - seed.midY },
        strength: .constant(0.25))
      Kinetics2D.CenterForce(center: .zero, strength: 0.05)
    }
    let simulation = Simulation(
      nodeCount: ids.count, links: links, forceField: force, alphaDecay: 0.03, position: seed.points)
    self.simulation = simulation
    while simulation.kinetics.alpha >= simulation.kinetics.alphaMin {
      simulation.tick()
    }
    publish()
    return true
  }

  /// Moves `id` to `point` (model space) and pins it there; call `step()` until it returns false.
  public func drag(_ id: String, to point: CGPoint) {
    guard let simulation, let i = index[id] else { return }
    let target = SIMD2(Double(point.x), Double(point.y))
    pinned[id] = target
    simulation.kinetics.position[i] = target
    simulation.kinetics.alpha = max(simulation.kinetics.alpha, 0.3)
    publish()
  }

  /// Unpins every node and lets the graph settle again.
  public func release() {
    pinned = [:]
    simulation?.kinetics.alpha = 0.5
  }

  /// Whether the graph is still settling (a step loop is worth running).
  public var isMoving: Bool {
    guard let simulation else { return false }
    return simulation.kinetics.alpha >= simulation.kinetics.alphaMin
  }

  /// One simulation step. Returns whether the graph is still moving.
  @discardableResult
  public func step() -> Bool {
    guard let simulation, simulation.kinetics.alpha >= simulation.kinetics.alphaMin else { return false }
    simulation.tick(iterations: 2)
    publish()
    return simulation.kinetics.alpha >= simulation.kinetics.alphaMin
  }

  /// The bounding box of every node, padded by half a node.
  public var bounds: CGRect {
    guard let shape, !positions.isEmpty else { return .zero }
    let xs = positions.values.map(\.x)
    let ys = positions.values.map(\.y)
    let half = shape.metrics.nodeSize
    return CGRect(
      x: (xs.min() ?? 0) - half.width / 2, y: (ys.min() ?? 0) - half.height / 2,
      width: (xs.max() ?? 0) - (xs.min() ?? 0) + half.width,
      height: (ys.max() ?? 0) - (ys.min() ?? 0) + half.height)
  }

  private func publish() {
    guard let simulation else { return }
    for (id, target) in pinned {
      if let i = index[id] { simulation.kinetics.position[i] = target }
    }
    var next: [String: CGPoint] = [:]
    for (i, id) in ids.enumerated() {
      let point = simulation.kinetics.position[i]
      next[id] = CGPoint(x: point.x, y: point.y)
    }
    positions = next
    frame += 1
  }

  /// Layered start positions, centered on the origin.
  static func seed(layers: [[String]], ids: [String], metrics: Metrics) -> (points: [SIMD2<Double>], midY: Double) {
    var byID: [String: SIMD2<Double>] = [:]
    let column = Double(metrics.nodeSize.width) * 1.2
    for (row, layer) in layers.enumerated() {
      for (col, id) in layer.enumerated() {
        let x = (Double(col) - Double(layer.count - 1) / 2) * column
        byID[id] = SIMD2(x, Double(row) * metrics.layerGap)
      }
    }
    let midY = Double(max(0, layers.count - 1)) * metrics.layerGap / 2
    // Nodes outside every layer start below the graph, spread out.
    let points = ids.enumerated().map { i, id in
      (byID[id] ?? SIMD2(Double(i % 4) * column, Double(layers.count + i / 4) * metrics.layerGap))
        - SIMD2(0, midY)
    }
    return (points, midY)
  }

  static func layerIndex(_ layers: [[String]]) -> [String: Int] {
    var result: [String: Int] = [:]
    for (row, layer) in layers.enumerated() {
      for id in layer { result[id] = row }
    }
    return result
  }
}

extension RunGraph.Edge {
  /// The parts of an edge that change the layout (not whether it was taken).
  struct Key: Equatable, Hashable {
    var source: String
    var target: String
  }

  var key: Key { Key(source: source, target: target) }
}
