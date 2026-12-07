import SupacodeRemoteKit
import SwiftUI

/// Fork (LangGraph runs): one LangGraph run drawn as its graph, live. Values
/// in, closures out: `LangGraphRunsView` (SupacodeFeatures) binds it for the
/// Mac inspector and Supacode Remote alike.
public struct RunGraphContent: View {
  let graph: RunGraph?
  let error: String?
  let selectedNodeID: String?
  let onSelectNode: (String?) -> Void

  public init(graph: RunGraph?, error: String?, selectedNodeID: String?, onSelectNode: @escaping (String?) -> Void) {
    self.graph = graph
    self.error = error
    self.selectedNodeID = selectedNodeID
    self.onSelectNode = onSelectNode
  }

  public var body: some View {
    VStack(spacing: 0) {
      if let graph {
        // Live runs tick their elapsed time each second; finished runs draw once.
        TimelineView(.periodic(from: .now, by: graph.isLive ? 1 : 3600)) { context in
          VStack(spacing: 0) {
            RunHeader(graph: graph, now: context.date)
            Divider()
            ScrollView([.horizontal, .vertical]) {
              RunGraphCanvas(graph: graph, now: context.date, selectedNodeID: selectedNodeID, onSelectNode: onSelectNode)
                .padding()
            }
            .defaultScrollAnchor(.top)
          }
        }
      } else if error == nil {
        ProgressView("Loading run…")
          .frame(maxWidth: .infinity, maxHeight: .infinity)
      }
    }
    .overlay(alignment: .bottom) {
      if let error {
        Label(error, systemImage: "exclamationmark.triangle")
          .font(.footnote)
          .foregroundStyle(.red)
          .padding(8)
          .background(.regularMaterial, in: .rect(cornerRadius: 8))
          .padding()
      }
    }
  }
}

/// Status, elapsed, tokens and cost for the whole run.
struct RunHeader: View {
  let graph: RunGraph
  let now: Date

  var body: some View {
    HStack(spacing: 8) {
      RunStatusGlyph(status: graph.status, isLive: graph.isLive)
      VStack(alignment: .leading, spacing: 2) {
        HStack(spacing: 6) {
          if let start = graph.startTime {
            Text(RunFormat.duration((graph.endTime ?? now).timeIntervalSince(start)))
          }
          if graph.tokens > 0 { Text("\(graph.tokens.formatted()) tok") }
          if graph.cost > 0 { Text(RunFormat.cost(graph.cost)) }
          if !graph.hasTopology { Text("path only").foregroundStyle(.tertiary) }
        }
        .font(.callout.monospacedDigit())
        .foregroundStyle(.secondary)
      }
      Spacer(minLength: 0)
    }
    .padding(.horizontal)
    .padding(.vertical, 8)
  }
}

/// The run's status as an SF Symbol in its system color.
public struct RunStatusGlyph: View {
  let status: LangSmithRunStatus?
  let isLive: Bool

  public init(status: LangSmithRunStatus?, isLive: Bool) {
    self.status = status
    self.isLive = isLive
  }

  public var body: some View {
    Group {
      if isLive {
        Image(systemName: "circle.dotted.circle")
          .symbolEffect(.rotate, options: .repeat(.continuous))
          .foregroundStyle(.blue)
      } else {
        switch status {
        case .success: Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
        case .error: Image(systemName: "xmark.octagon.fill").foregroundStyle(.red)
        case .interrupted: Image(systemName: "pause.circle.fill").foregroundStyle(.orange)
        default: Image(systemName: "circle").foregroundStyle(.secondary)
        }
      }
    }
    .accessibilityLabel(isLive ? "Running" : (status?.rawValue ?? "Unknown"))
  }
}

/// Lays the graph out by layer (`RunGraph.layers`) and draws edges behind the nodes.
struct RunGraphCanvas: View {
  let graph: RunGraph
  let now: Date
  let selectedNodeID: String?
  let onSelectNode: (String?) -> Void

  @ScaledMetric(relativeTo: .body) private var nodeWidth: CGFloat = 150
  @ScaledMetric(relativeTo: .body) private var nodeHeight: CGFloat = 52
  @ScaledMetric(relativeTo: .body) private var columnGap: CGFloat = 20
  @ScaledMetric(relativeTo: .body) private var rowGap: CGFloat = 40

  var body: some View {
    let geometry = RunGraphGeometry(
      layers: graph.layers, nodeSize: CGSize(width: nodeWidth, height: nodeHeight), columnGap: columnGap, rowGap: rowGap)
    ZStack(alignment: .topLeading) {
      Canvas { context, _ in
        for edge in graph.edges {
          guard let from = geometry.centers[edge.source], let to = geometry.centers[edge.target] else { continue }
          let path = geometry.path(from: from, to: to, isBack: edge.isBack)
          let style = StrokeStyle(lineWidth: edge.taken ? 2 : 1, lineCap: .round, dash: edge.conditional ? [4, 4] : [])
          let shading: GraphicsContext.Shading = edge.taken ? .color(.accentColor) : .style(.tertiary)
          context.stroke(path.line, with: shading, style: style)
          context.fill(path.arrow, with: shading)
        }
      }
      .frame(width: geometry.size.width, height: geometry.size.height)
      .accessibilityHidden(true)

      ForEach(graph.nodes) { node in
        if let center = geometry.centers[node.id] {
          Button {
            onSelectNode(node.isTerminal ? nil : node.id)
          } label: {
            RunNodeChip(node: node, now: now, isSelected: node.id == selectedNodeID)
              .frame(
                width: node.isTerminal ? nodeWidth * 0.5 : nodeWidth,
                height: node.isTerminal ? nodeHeight * 0.55 : nodeHeight)
          }
          .buttonStyle(.plain)
          .disabled(node.isTerminal)
          .help(node.isTerminal ? node.label : "Show \(node.label) details")
          .position(center)
        }
      }
    }
    .frame(width: geometry.size.width, height: geometry.size.height, alignment: .topLeading)
  }
}

/// Where each node sits, and the edge curves between them.
struct RunGraphGeometry {
  var centers: [String: CGPoint] = [:]
  var size: CGSize
  let nodeSize: CGSize

  init(layers: [[String]], nodeSize: CGSize, columnGap: CGFloat, rowGap: CGFloat) {
    self.nodeSize = nodeSize
    let widest = max(1, layers.map(\.count).max() ?? 1)
    let column = nodeSize.width + columnGap
    // Room on the right for loop edges.
    let loopMargin = columnGap * 2
    size = CGSize(
      width: CGFloat(widest) * column + loopMargin,
      height: CGFloat(max(1, layers.count)) * (nodeSize.height + rowGap))
    for (row, layer) in layers.enumerated() {
      let rowWidth = CGFloat(layer.count) * column
      let left = (CGFloat(widest) * column - rowWidth) / 2
      for (index, id) in layer.enumerated() {
        centers[id] = CGPoint(
          x: left + column * (CGFloat(index) + 0.5),
          y: CGFloat(row) * (nodeSize.height + rowGap) + nodeSize.height / 2 + rowGap / 2)
      }
    }
  }

  struct EdgePath {
    var line: Path
    var arrow: Path
  }

  func path(from: CGPoint, to: CGPoint, isBack: Bool) -> EdgePath {
    var line = Path()
    let tip: CGPoint
    let direction: CGVector
    if isBack {
      // Loops leave the source's right edge and come back into the target's right edge.
      let start = CGPoint(x: from.x + nodeSize.width / 2, y: from.y)
      tip = CGPoint(x: to.x + nodeSize.width / 2, y: to.y)
      let bulge = max(start.x, tip.x) + nodeSize.height
      line.move(to: start)
      line.addCurve(to: tip, control1: CGPoint(x: bulge, y: start.y), control2: CGPoint(x: bulge, y: tip.y))
      direction = CGVector(dx: -1, dy: 0)
    } else {
      let start = CGPoint(x: from.x, y: from.y + nodeSize.height / 2)
      tip = CGPoint(x: to.x, y: to.y - nodeSize.height / 2)
      let midY = (start.y + tip.y) / 2
      line.move(to: start)
      line.addCurve(to: tip, control1: CGPoint(x: start.x, y: midY), control2: CGPoint(x: tip.x, y: midY))
      direction = CGVector(dx: 0, dy: 1)
    }
    var arrow = Path()
    let length: CGFloat = 7
    let half: CGFloat = 4
    let base = CGPoint(x: tip.x - direction.dx * length, y: tip.y - direction.dy * length)
    let normal = CGVector(dx: -direction.dy, dy: direction.dx)
    arrow.move(to: tip)
    arrow.addLine(to: CGPoint(x: base.x + normal.dx * half, y: base.y + normal.dy * half))
    arrow.addLine(to: CGPoint(x: base.x - normal.dx * half, y: base.y - normal.dy * half))
    arrow.closeSubpath()
    return EdgePath(line: line, arrow: arrow)
  }
}

/// One node: name, then time in node, model and loop count.
struct RunNodeChip: View {
  let node: RunGraph.Node
  let now: Date
  let isSelected: Bool

  var body: some View {
    let shape = RoundedRectangle(cornerRadius: node.isTerminal ? 20 : 10, style: .continuous)
    VStack(spacing: 2) {
      Text(node.label)
        .font(node.isTerminal ? .caption : .callout.weight(.medium))
        .lineLimit(1)
        .truncationMode(.middle)
      if !node.isTerminal, let detail = RunFormat.detail(node, now: now) {
        Text(detail)
          .font(.caption2.monospacedDigit())
          .foregroundStyle(.secondary)
          .lineLimit(1)
      }
    }
    .padding(.horizontal, 6)
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .foregroundStyle(node.state == .notReached ? AnyShapeStyle(.secondary) : AnyShapeStyle(.primary))
    .background(shape.fill(RunFormat.tint(node.state).opacity(node.state == .notReached ? 0.04 : 0.14)))
    .overlay {
      if node.state == .running {
        shape.strokeBorder(RunFormat.tint(node.state), lineWidth: 2)
          .phaseAnimator([0.35, 1]) { view, opacity in view.opacity(opacity) } animation: { _ in .easeInOut(duration: 0.8) }
      } else {
        shape.strokeBorder(
          RunFormat.tint(node.state).opacity(node.state == .notReached ? 0.3 : 0.8),
          style: StrokeStyle(lineWidth: isSelected ? 2.5 : 1, dash: node.state == .notReached ? [3, 3] : []))
      }
    }
    .overlay(alignment: .topTrailing) {
      if node.visits > 1 {
        Text("×\(node.visits)")
          .font(.caption2.monospacedDigit().weight(.semibold))
          .padding(.horizontal, 4)
          .background(.background, in: .capsule)
          .offset(x: 4, y: -6)
      }
    }
    .contentShape(shape)
    .accessibilityElement(children: .combine)
    .accessibilityValue(RunFormat.stateName(node.state))
  }
}

/// Shared wording for durations, models and money.
public enum RunFormat {
  public static func duration(_ seconds: TimeInterval) -> String {
    let seconds = max(0, seconds)
    if seconds < 1 { return "\(Int(seconds * 1000))ms" }
    if seconds < 60 { return seconds < 10 ? String(format: "%.1fs", seconds) : "\(Int(seconds))s" }
    let total = Int(seconds)
    if total < 3600 { return String(format: "%dm%02ds", total / 60, total % 60) }
    return String(format: "%dh%02dm", total / 3600, (total % 3600) / 60)
  }

  /// `claude-sonnet-5-5` → `sonnet`.
  public static func shortModel(_ model: String) -> String {
    let trimmed = model.hasPrefix("claude-") ? String(model.dropFirst("claude-".count)) : model
    return trimmed.split(separator: "-").first { !$0.allSatisfy(\.isNumber) }.map(String.init) ?? trimmed
  }

  public static func models(_ node: RunGraph.Node) -> String? {
    guard !node.models.isEmpty else { return nil }
    let names = node.models.map(shortModel)
    let joined = names.joined(separator: node.usedFallback ? "→" : "+")
    return node.effort.map { "\(joined):\($0)" } ?? joined
  }

  public static func cost(_ value: Double) -> String {
    value.formatted(.currency(code: "USD").precision(.fractionLength(value < 1 ? 3 : 2)))
  }

  static func detail(_ node: RunGraph.Node, now: Date) -> String? {
    var parts: [String] = []
    if node.state == .running {
      parts.append("▶ " + duration(node.elapsed(now: now)))
    } else if node.visits > 0 {
      parts.append(duration(node.duration))
    }
    if let models = models(node) { parts.append(models) }
    if node.state == .interrupted { parts.append("waiting") }
    return parts.isEmpty ? nil : parts.joined(separator: " · ")
  }

  public static func tint(_ state: RunGraph.NodeState) -> Color {
    switch state {
    case .notReached: .secondary
    case .running: .blue
    case .done: .green
    case .error: .red
    case .interrupted: .orange
    }
  }

  public static func stateName(_ state: RunGraph.NodeState) -> String {
    switch state {
    case .notReached: "Not reached"
    case .running: "Running"
    case .done: "Done"
    case .error: "Failed"
    case .interrupted: "Waiting on a human"
    }
  }
}
