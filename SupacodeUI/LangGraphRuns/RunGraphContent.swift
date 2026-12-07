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
            RunGraphCanvas(graph: graph, now: context.date, selectedNodeID: selectedNodeID, onSelectNode: onSelectNode)
              .frame(maxWidth: .infinity, maxHeight: .infinity)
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

/// The run graph as a force layout: drag a node and the rest settle around
/// it; drag the background to pan, pinch to zoom. Lines are solid: a taken
/// edge is drawn in the accent color, one not taken (yet) stays faint.
struct RunGraphCanvas: View {
  let graph: RunGraph
  let now: Date
  let selectedNodeID: String?
  let onSelectNode: (String?) -> Void

  @ScaledMetric(relativeTo: .body) private var nodeWidth: CGFloat = 150
  @ScaledMetric(relativeTo: .body) private var nodeHeight: CGFloat = 64
  @ScaledMetric(relativeTo: .body) private var layerGap: CGFloat = 110

  @State private var layout = RunGraphForceLayout()
  @State private var viewport = RunGraphViewport()
  @State private var size: CGSize = .zero
  @State private var settleToken = 0
  /// The node under the finger and where on it the finger landed (model space).
  @State private var grab: (id: String, offset: CGSize)?
  @GestureState private var pan: CGSize = .zero
  @GestureState private var magnify: CGFloat = 1

  private var metrics: RunGraphForceLayout.Metrics {
    .init(nodeSize: CGSize(width: nodeWidth, height: nodeHeight), layerGap: layerGap)
  }

  private var transform: RunGraphViewport.Transform {
    viewport.transform(in: size, pan: pan, magnify: magnify)
  }

  var body: some View {
    let transform = transform
    ZStack {
      Color.clear
        .contentShape(.rect)
        .gesture(panGesture)
        .simultaneousGesture(magnifyGesture)
        .accessibilityHidden(true)
      Canvas { context, _ in
        for edge in graph.edges {
          guard let from = layout.positions[edge.source], let to = layout.positions[edge.target] else { continue }
          let path = RunGraphEdgePath(
            from: transform.apply(from), to: transform.apply(to),
            targetHalfSize: halfSize(of: edge.target, scale: transform.scale))
          let shading: GraphicsContext.Shading = edge.taken ? .color(.accentColor) : .style(.tertiary)
          context.stroke(path.line, with: shading, style: StrokeStyle(lineWidth: edge.taken ? 2 : 1, lineCap: .round))
          context.fill(path.arrow, with: shading)
        }
      }
      .allowsHitTesting(false)
      .accessibilityHidden(true)

      ForEach(graph.nodes) { node in
        if let point = layout.positions[node.id] {
          nodeView(node)
            .scaleEffect(transform.scale)
            .position(transform.apply(point))
        }
      }
    }
    .coordinateSpace(.named(Self.space))
    .clipped()
    .onGeometryChange(for: CGSize.self, of: \.size) { newSize in
      let first = size == .zero
      size = newSize
      if first { viewport.fit(layout.bounds, in: newSize) }
    }
    .overlay(alignment: .topTrailing) { controls }
    .task(id: settleToken) {
      while layout.step() {
        try? await Task.sleep(for: .milliseconds(16))
      }
    }
    .onAppear { relayout() }
    .onChange(of: graph) { relayout() }
    .onChange(of: metrics) { relayout() }
  }

  private static let space = "run-graph"

  /// Fits the view only when the layout was rebuilt (a new graph shape), never
  /// for a live update or while nodes settle, so a drag doesn't re-center the pane.
  private func relayout() {
    if layout.update(for: graph, metrics: metrics) { viewport.fit(layout.bounds, in: size) }
  }

  private func dragged(_ id: String, _ value: DragGesture.Value) {
    let finger = transform.invert(value.location)
    if grab?.id != id {
      let start = transform.invert(value.startLocation)
      let center = layout.positions[id] ?? start
      grab = (id, CGSize(width: center.x - start.x, height: center.y - start.y))
    }
    let offset = grab?.offset ?? .zero
    let wasMoving = layout.isMoving
    layout.drag(id, to: CGPoint(x: finger.x + offset.width, y: finger.y + offset.height))
    // One step loop at a time: restarting it on every finger move made the graph lurch.
    if !wasMoving { settleToken += 1 }
  }

  private func halfSize(of id: String, scale: CGFloat) -> CGSize {
    let terminal = graph.nodes.first { $0.id == id }?.isTerminal ?? false
    let size = terminal ? CGSize(width: nodeWidth * 0.5, height: nodeHeight * 0.55) : metrics.nodeSize
    return CGSize(width: size.width * scale / 2, height: size.height * scale / 2)
  }

  private func nodeView(_ node: RunGraph.Node) -> some View {
    Button {
      onSelectNode(node.isTerminal ? nil : node.id)
    } label: {
      RunNodeChip(node: node, now: now, isSelected: node.id == selectedNodeID)
        .frame(
          width: node.isTerminal ? nodeWidth * 0.5 : nodeWidth,
          height: node.isTerminal ? nodeHeight * 0.55 : nodeHeight)
    }
    .buttonStyle(.plain)
    .help(node.isTerminal ? node.label : "Show \(node.label) details; drag to move it")
    .highPriorityGesture(
      DragGesture(minimumDistance: 4, coordinateSpace: .named(Self.space))
        .onChanged { value in dragged(node.id, value) }
        .onEnded { _ in grab = nil }
    )
  }

  private var controls: some View {
    HStack(spacing: 4) {
      Button("Fit", systemImage: "arrow.up.left.and.arrow.down.right") {
        viewport.fit(layout.bounds, in: size)
      }
      .help("Fit the whole graph in the pane")
      Button("Untangle", systemImage: "arrow.trianglehead.counterclockwise") {
        layout.release()
        settleToken += 1
      }
      .help("Let go of moved nodes and settle the graph again")
    }
    .labelStyle(.iconOnly)
    .buttonStyle(.bordered)
    .controlSize(.small)
    .padding(8)
  }

  private var panGesture: some Gesture {
    DragGesture(minimumDistance: 2)
      .updating($pan) { value, state, _ in state = value.translation }
      .onEnded { value in viewport.offset += value.translation }
  }

  private var magnifyGesture: some Gesture {
    MagnifyGesture()
      .updating($magnify) { value, state, _ in state = value.magnification }
      .onEnded { value in viewport.zoom(by: value.magnification) }
  }
}

/// Pan and zoom of the graph in its pane.
struct RunGraphViewport: Equatable {
  var offset: CGSize = .zero
  var scale: CGFloat = 1

  static let scaleRange: ClosedRange<CGFloat> = 0.25...2

  /// Model space to pane space.
  struct Transform {
    var center: CGPoint
    var offset: CGSize
    var scale: CGFloat

    func apply(_ point: CGPoint) -> CGPoint {
      CGPoint(x: center.x + offset.width + point.x * scale, y: center.y + offset.height + point.y * scale)
    }

    func invert(_ point: CGPoint) -> CGPoint {
      CGPoint(x: (point.x - center.x - offset.width) / scale, y: (point.y - center.y - offset.height) / scale)
    }
  }

  func transform(in size: CGSize, pan: CGSize, magnify: CGFloat) -> Transform {
    Transform(
      center: CGPoint(x: size.width / 2, y: size.height / 2),
      offset: CGSize(width: offset.width + pan.width, height: offset.height + pan.height),
      scale: (scale * magnify).clamped(to: Self.scaleRange))
  }

  mutating func zoom(by factor: CGFloat) {
    scale = (scale * factor).clamped(to: Self.scaleRange)
  }

  /// Scales and centers `bounds` (model space) to fill `size`, never above 1×.
  mutating func fit(_ bounds: CGRect, in size: CGSize) {
    guard bounds.width > 0, bounds.height > 0, size.width > 0, size.height > 0 else { return }
    let margin: CGFloat = 0.9
    scale = min(size.width / bounds.width, size.height / bounds.height, 1) * margin
    scale = scale.clamped(to: Self.scaleRange)
    offset = CGSize(width: -bounds.midX * scale, height: -bounds.midY * scale)
  }
}

extension CGSize {
  static func += (lhs: inout CGSize, rhs: CGSize) {
    lhs = CGSize(width: lhs.width + rhs.width, height: lhs.height + rhs.height)
  }
}

extension Comparable {
  func clamped(to range: ClosedRange<Self>) -> Self { min(max(self, range.lowerBound), range.upperBound) }
}

/// A gently curved edge from one node to the edge of the next, with an arrowhead.
/// The bend keeps A→B and B→A apart.
struct RunGraphEdgePath {
  var line = Path()
  var arrow = Path()

  init(from: CGPoint, to: CGPoint, targetHalfSize: CGSize) {
    let dx = to.x - from.x
    let dy = to.y - from.y
    let length = max(hypot(dx, dy), 0.001)
    let normal = CGVector(dx: -dy / length, dy: dx / length)
    let bend = min(length * 0.12, 40)
    let control = CGPoint(x: (from.x + to.x) / 2 + normal.dx * bend, y: (from.y + to.y) / 2 + normal.dy * bend)
    // Stop at the target's border, along the curve's last tangent.
    let tx = to.x - control.x
    let ty = to.y - control.y
    let tangent = max(hypot(tx, ty), 0.001)
    let ux = tx / tangent
    let uy = ty / tangent
    let reach = min(
      abs(ux) > 0.001 ? targetHalfSize.width / abs(ux) : .infinity,
      abs(uy) > 0.001 ? targetHalfSize.height / abs(uy) : .infinity)
    let tip = CGPoint(x: to.x - ux * reach, y: to.y - uy * reach)
    line.move(to: from)
    line.addQuadCurve(to: tip, control: control)
    let head: CGFloat = 7
    let base = CGPoint(x: tip.x - ux * head, y: tip.y - uy * head)
    arrow.move(to: tip)
    arrow.addLine(to: CGPoint(x: base.x - uy * 4, y: base.y + ux * 4))
    arrow.addLine(to: CGPoint(x: base.x + uy * 4, y: base.y - ux * 4))
    arrow.closeSubpath()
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
      // The model gets its own line: unlike the time, it can't be read off the graph.
      if !node.isTerminal, let models = RunFormat.models(node) {
        Text(models)
          .font(.caption2.monospaced())
          .foregroundStyle(.secondary)
          .lineLimit(1)
          .truncationMode(.middle)
      }
    }
    .padding(.horizontal, 6)
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .foregroundStyle(node.state == .notReached ? AnyShapeStyle(.secondary) : AnyShapeStyle(.primary))
    // Tint over an opaque fill, so lines behind a node don't show through.
    .background(shape.fill(RunFormat.tint(node.state).opacity(node.state == .notReached ? 0.04 : 0.14)))
    .background(.background, in: shape)
    .overlay {
      if node.state == .running {
        shape.strokeBorder(RunFormat.tint(node.state), lineWidth: 2)
          .phaseAnimator([0.35, 1]) { view, opacity in view.opacity(opacity) } animation: { _ in .easeInOut(duration: 0.8) }
      } else {
        shape.strokeBorder(
          RunFormat.tint(node.state).opacity(node.state == .notReached ? 0.3 : 0.8),
          lineWidth: isSelected ? 2.5 : 1)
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
