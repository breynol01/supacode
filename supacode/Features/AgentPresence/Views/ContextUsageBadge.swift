import SupacodeSettingsShared
import SwiftUI

/// Small ring plus percentage showing how much of an agent's context window the
/// deepest session on a sidebar row has used. The ring fills as the session gets
/// deeper and warms to orange, then red, as it nears auto-compaction.
struct ContextUsageBadge: View, Equatable {
  let usedPercent: Int
  @ScaledMetric(relativeTo: .caption) private var ringSize: CGFloat = 10
  @ScaledMetric(relativeTo: .caption) private var lineWidth: CGFloat = 2

  static func == (lhs: Self, rhs: Self) -> Bool { lhs.usedPercent == rhs.usedPercent }

  enum Level: Equatable {
    case normal
    case elevated
    case critical

    init(usedPercent: Int) {
      switch usedPercent {
      case ..<60: self = .normal
      case 60..<85: self = .elevated
      default: self = .critical
      }
    }

    var style: AnyShapeStyle {
      switch self {
      case .normal: AnyShapeStyle(.secondary)
      case .elevated: AnyShapeStyle(.orange)
      case .critical: AnyShapeStyle(.red)
      }
    }
  }

  var body: some View {
    let level = Level(usedPercent: usedPercent)
    let fraction = Double(min(100, max(0, usedPercent))) / 100
    HStack(spacing: 3) {
      ZStack {
        Circle()
          .stroke(.quaternary, lineWidth: lineWidth)
        Circle()
          .trim(from: 0, to: fraction)
          .stroke(level.style, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
          .rotationEffect(.degrees(-90))
      }
      .frame(width: ringSize, height: ringSize)
      Text("\(usedPercent)%")
        .appFont(.caption)
        .monospacedDigit()
        .foregroundStyle(level.style)
    }
    .help("Context used: \(usedPercent)% (Claude auto-compacts near 100%)")
    .accessibilityElement(children: .ignore)
    .accessibilityLabel("Context \(usedPercent) percent used")
    .animation(.easeInOut(duration: 0.2), value: usedPercent)
  }
}
