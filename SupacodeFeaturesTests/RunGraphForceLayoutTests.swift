import CoreGraphics
import Foundation
import SupacodeRemoteKit
import SupacodeUI
import Testing

@MainActor
struct RunGraphForceLayoutTests {
  static let metrics = RunGraphForceLayout.Metrics(nodeSize: CGSize(width: 150, height: 52), layerGap: 110)

  static func graph(taken: Bool = false) -> RunGraph {
    let ids = ["__start__", "scan", "route", "fix", "review", "__end__"]
    let topology = LangGraphTopology(
      nodes: ids.map { .init(id: $0) },
      edges: [
        .init(source: "__start__", target: "scan"),
        .init(source: "scan", target: "route"),
        .init(source: "route", target: "fix", conditional: true),
        .init(source: "route", target: "review", conditional: true),
        .init(source: "fix", target: "review"),
        .init(source: "review", target: "route", conditional: true),
        .init(source: "review", target: "__end__", conditional: true),
      ])
    let root = LangSmithRun(
      id: "root", traceID: "root", projectID: "p1", name: "loop", runType: "chain",
      status: taken ? .success : .pending, startTime: Date(timeIntervalSince1970: 0),
      endTime: taken ? Date(timeIntervalSince1970: 9) : nil)
    return RunGraph.build(root: root, runs: [root], topology: topology)
  }

  @Test func settlesAtOnceWithNodesApartAndFlowingDown() {
    let layout = RunGraphForceLayout()
    layout.update(for: Self.graph(), metrics: Self.metrics)
    let points = layout.positions
    #expect(points.count == 6)
    #expect(points.values.allSatisfy { $0.x.isFinite && $0.y.isFinite })
    // Settled: no step left to take.
    #expect(layout.step() == false)
    let values = Array(points.values)
    for i in values.indices {
      for j in values.indices where j > i {
        #expect(hypot(values[i].x - values[j].x, values[i].y - values[j].y) > 60)
      }
    }
    let start = points["__start__"]?.y ?? 0
    let end = points["__end__"]?.y ?? 0
    #expect(start < end)
  }

  @Test func aDraggedNodeStaysWhereItIsDroppedAndTheRestSettle() {
    let layout = RunGraphForceLayout()
    #expect(layout.update(for: Self.graph(), metrics: Self.metrics))
    #expect(!layout.isMoving)
    let target = CGPoint(x: 600, y: -400)
    layout.drag("fix", to: target)
    #expect(layout.isMoving)
    var steps = 0
    while layout.step(), steps < 2_000 { steps += 1 }
    #expect(steps < 2_000)
    #expect(layout.positions["fix"] == target)
  }

  @Test func aStatusChangeKeepsTheLayout() {
    let layout = RunGraphForceLayout()
    layout.update(for: Self.graph(), metrics: Self.metrics)
    layout.drag("scan", to: CGPoint(x: 300, y: 0))
    while layout.step() {}
    let before = layout.positions
    // A live update is not a new layout, so the pane must not re-fit (and jump) for it.
    #expect(!layout.update(for: Self.graph(taken: true), metrics: Self.metrics))
    #expect(layout.positions == before)
  }
}

struct RunFormatModelTests {
  @Test func nodeModelLineReadsLikeGraphView() {
    var node = RunGraph.Node(id: "work")
    #expect(RunFormat.models(node) == nil)
    node.models = ["claude-fable-5-2"]
    node.effort = "low"
    #expect(RunFormat.models(node) == "fable:low")
    node.models.append("claude-sonnet-5-5")
    node.usedFallback = true
    #expect(RunFormat.models(node) == "fable→sonnet:low")
  }
}
