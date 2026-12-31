import SupacodeRemoteKit
import SwiftUI

/// Orange unread marker. The Mac wraps it in its notification popover.
public struct SidebarUnreadDot: View, Equatable {
  public let count: Int

  public init(count: Int) {
    self.count = count
  }

  public var body: some View {
    Circle()
      .fill(.orange)
      .frame(width: 6, height: 6)
      .accessibilityLabel(count == 1 ? "1 unread notification" : "\(count) unread notifications")
      .accessibilityIdentifier("sidebar-unread")
  }
}

/// Sleep marker: every tab in the worktree is hibernated.
public struct SidebarDormantIndicator: View, Equatable {
  public init() {}

  public var body: some View {
    // The zzz glyph draws thinner than its neighbors and its tail skews the
    // optical center; compensate to match the wifi glyph.
    Image(systemName: "zzz")
      .imageScale(.small)
      .sidebarFont(.subheadline, weight: .semibold)
      .offset(y: 0.5)
      .foregroundStyle(.secondary)
      .help("Hibernated to save resources. Select to reconnect.")
      .accessibilityLabel("Hibernated")
  }
}

public struct SidebarDiffStatsBadge: View, Equatable {
  let diff: SidebarRowPresentation.DiffStats
  @Environment(\.backgroundProminence) private var backgroundProminence

  public init(diff: SidebarRowPresentation.DiffStats) {
    self.diff = diff
  }

  public static func == (lhs: Self, rhs: Self) -> Bool { lhs.diff == rhs.diff }

  public var body: some View {
    let isEmphasized = backgroundProminence == .increased
    HStack(spacing: 2) {
      Text("+\(diff.added)")
        .foregroundStyle(isEmphasized ? AnyShapeStyle(.secondary) : AnyShapeStyle(.green))
      Text("-\(diff.removed)")
        .foregroundStyle(isEmphasized ? AnyShapeStyle(.secondary) : AnyShapeStyle(.red))
    }
    .sidebarFont(.caption)
    .monospacedDigit()
    .accessibilityElement(children: .ignore)
    .accessibilityLabel("\(diff.added) lines added, \(diff.removed) removed")
    .transition(.blurReplace)
  }
}

public struct SidebarPullRequestBadge: View, Equatable {
  let badge: SidebarRowPresentation.PullRequestBadge
  @Environment(\.backgroundProminence) private var backgroundProminence

  public init(badge: SidebarRowPresentation.PullRequestBadge) {
    self.badge = badge
  }

  public static func == (lhs: Self, rhs: Self) -> Bool { lhs.badge == rhs.badge }

  public var body: some View {
    let isEmphasized = backgroundProminence == .increased
    let color = isEmphasized ? nil : badge.review?.color
    Text(badge.text)
      .sidebarFont(.caption)
      .foregroundStyle(color.map(AnyShapeStyle.init) ?? AnyShapeStyle(.secondary))
      .help(badge.review.map { "\(badge.text) · \($0.label)" } ?? "")
      .accessibilityLabel(badge.review.map { "\(badge.text), \($0.label)" } ?? badge.text)
      .accessibilityIdentifier("sidebar-pull-request")
      .transition(.blurReplace)
  }
}

/// Ring plus percentage: how much of the deepest agent session's context
/// window is used. Warms to orange, then red, as it nears auto-compaction.
public struct SidebarContextDial: View, Equatable {
  let usage: SidebarRowPresentation.ContextUsage
  @ScaledMetric(relativeTo: .caption) private var ringSize: CGFloat = 10
  @ScaledMetric(relativeTo: .caption) private var lineWidth: CGFloat = 2

  public init(usage: SidebarRowPresentation.ContextUsage) {
    self.usage = usage
  }

  public static func == (lhs: Self, rhs: Self) -> Bool { lhs.usage == rhs.usage }

  public var body: some View {
    let style = usage.level.style
    HStack(spacing: 3) {
      ZStack {
        Circle().stroke(.quaternary, lineWidth: lineWidth)
        Circle()
          .trim(from: 0, to: usage.fraction)
          .stroke(style, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
          .rotationEffect(.degrees(-90))
      }
      .frame(width: ringSize, height: ringSize)
      Text("\(usage.percent)%")
        .sidebarFont(.caption)
        .monospacedDigit()
        .foregroundStyle(style)
    }
    .help("Context used: \(usage.percent)% (Claude auto-compacts near 100%)")
    .accessibilityElement(children: .ignore)
    .accessibilityLabel("Context \(usage.percent) percent used")
    .accessibilityIdentifier("sidebar-context")
    .animation(.easeInOut(duration: 0.2), value: usage.percent)
  }
}

/// Hourglass for an idle agent still waiting on work it started; the tooltip
/// names the commands.
public struct SidebarBackgroundWorkIndicator: View, Equatable {
  let commands: [String]

  public init(commands: [String]) {
    self.commands = commands
  }

  public var body: some View {
    Image(systemName: "hourglass")
      .imageScale(.small)
      .sidebarFont(.subheadline, weight: .semibold)
      .foregroundStyle(.secondary)
      .symbolEffect(.pulse, options: .repeating)
      .help(Self.helpText(commands))
      .accessibilityLabel("Waiting on background work")
      .transition(.blurReplace)
  }

  public static func helpText(_ commands: [String]) -> String {
    let lines = commands.prefix(5).map { command in
      command.count > 120 ? String(command.prefix(117)) + "…" : command
    }
    let more = commands.count > 5 ? "\n+\(commands.count - 5) more" : ""
    return "Waiting on background work:\n" + lines.joined(separator: "\n") + more
  }
}

// MARK: - Agents.

/// Up to three overlapping agent badges, then `+N`.
public struct SidebarAgentStack: View, Equatable {
  let agents: [SidebarRowPresentation.Agent]
  let size: CGFloat
  let maxVisible: Int

  public init(agents: [SidebarRowPresentation.Agent], size: CGFloat = 16, maxVisible: Int = 3) {
    self.agents = agents
    self.size = size
    self.maxVisible = maxVisible
  }

  private struct Slot: Identifiable {
    let agent: SidebarRowPresentation.Agent
    let occurrence: Int
    let zIndex: Double
    var id: String { "\(agent.agentID)#\(occurrence)" }
  }

  /// Per-(agent, occurrence) identity stays stable when the urgency sort moves
  /// agents between slots.
  private var slots: [Slot] {
    let visible = agents.prefix(maxVisible)
    var counts: [String: Int] = [:]
    return visible.enumerated().map { index, agent in
      let occurrence = counts[agent.agentID, default: 0]
      counts[agent.agentID] = occurrence + 1
      return Slot(agent: agent, occurrence: occurrence, zIndex: Double(visible.count - index))
    }
  }

  public var body: some View {
    let overflow = max(0, agents.count - maxVisible)
    HStack(spacing: 4) {
      HStack(spacing: -size * 0.35) {
        ForEach(slots) { slot in
          SidebarAgentBadge(agent: slot.agent, size: size).zIndex(slot.zIndex)
        }
      }
      if overflow > 0 {
        Text("+\(overflow)")
          .font(.system(size: size * 0.7, weight: .semibold, design: .rounded))
          .monospacedDigit()
          .foregroundStyle(.secondary)
          .lineLimit(1)
          .fixedSize(horizontal: true, vertical: false)
      }
    }
    .accessibilityElement(children: .ignore)
    .accessibilityLabel("Agents: \(agents.map(\.activityDescription).joined(separator: ", "))")
    .accessibilityIdentifier("sidebar-agents")
  }
}

/// Circular badge with the agent's mark. Waiting on you flips the badge's
/// color scheme; an error knocks the mark out of a red disc; compacting pulses.
public struct SidebarAgentBadge: View {
  let agent: SidebarRowPresentation.Agent
  let size: CGFloat
  @Environment(\.pixelLength) private var pixelLength
  @Environment(\.colorScheme) private var colorScheme

  public init(agent: SidebarRowPresentation.Agent, size: CGFloat = 16) {
    self.agent = agent
    self.size = size
  }

  public var body: some View {
    let isError = agent.activity == .error
    let resolvedScheme: ColorScheme =
      agent.activity == .awaitingInput ? (colorScheme == .dark ? .light : .dark) : colorScheme
    let markColor: Color =
      isError ? (resolvedScheme == .dark ? .black : .white) : (resolvedScheme == .dark ? .white : .black)
    mark(isError: isError)
      .accessibilityLabel(agent.activityDescription)
      .padding(size * 0.18)
      .frame(width: size, height: size)
      .foregroundStyle(markColor)
      .background(
        (isError ? AnyShapeStyle(.red) : AnyShapeStyle(.bar))
          .shadow(.drop(color: .black.opacity(0.05), radius: 1, x: 0, y: 1)),
        in: .circle
      )
      .overlay(Circle().strokeBorder(.separator, lineWidth: pixelLength))
      .environment(\.colorScheme, resolvedScheme)
      .help(agent.activityDescription)
      .animation(.smooth, value: agent.activity)
      .modifier(SidebarPulse(isActive: agent.activity == .compacting))
  }

  @ViewBuilder
  private func mark(isError: Bool) -> some View {
    if SidebarAssets.exists(agent.assetName) {
      // Without an explicit mode the catalog's template intent applies; the
      // error badge forces template so a full-color mark still knocks out.
      if isError {
        Image(agent.assetName).renderingMode(.template).resizable().aspectRatio(contentMode: .fit)
      } else {
        Image(agent.assetName).resizable().aspectRatio(contentMode: .fit)
      }
    } else {
      Text(String(agent.displayName.prefix(1)))
        .font(.system(size: size * 0.55, weight: .bold, design: .rounded))
    }
  }
}

// MARK: - Running scripts.

/// Ping dot for running scripts: one tint pings steadily, several cycle.
public struct SidebarScriptPingDot: View {
  let tints: [SidebarRowPresentation.Tint]
  let size: CGFloat
  let showsSolidCenter: Bool
  @Environment(\.backgroundProminence) private var backgroundProminence
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.pixelLength) private var pixelLength

  public init(tints: [SidebarRowPresentation.Tint], size: CGFloat, showsSolidCenter: Bool) {
    self.tints = tints
    self.size = size
    self.showsSolidCenter = showsSolidCenter
  }

  private var colors: [Color] {
    guard backgroundProminence != .increased else { return [.primary] }
    var seen = Set<SidebarRowPresentation.Tint>()
    return tints.compactMap { seen.insert($0).inserted ? $0.color : nil }
  }

  public var body: some View {
    let colors = colors
    Group {
      if colors.count <= 1 || reduceMotion {
        dot(colors.first ?? .green)
      } else {
        TimelineView(.periodic(from: .now, by: 2.0)) { timeline in
          let index = (Int(timeline.date.timeIntervalSinceReferenceDate) / 2) % colors.count
          dot(colors[index]).animation(.easeInOut(duration: 0.6), value: index)
        }
      }
    }
    .accessibilityLabel("Run script active")
  }

  private func dot(_ color: Color) -> some View {
    ZStack {
      ring(color)
      if showsSolidCenter {
        Circle().fill(color).frame(width: size, height: size)
      }
    }
  }

  @ViewBuilder
  private func ring(_ color: Color) -> some View {
    let ring = Circle().stroke(color, lineWidth: pixelLength).frame(width: size, height: size)
    if reduceMotion {
      ring.opacity(0.6)
    } else {
      ring.phaseAnimator([false, true]) { content, expanded in
        content.scaleEffect(expanded ? 2 : 1).opacity(expanded ? 0 : 0.6)
      } animation: { expanded in
        expanded ? .easeOut(duration: 1) : .linear(duration: 0.001)
      }
    }
  }
}
