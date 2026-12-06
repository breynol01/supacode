import SwiftUI

/// Pulses the badge while the agent compacts context: it contracts, shivers, and
/// settles back, then rests before the next pulse. Deliberately quieter than a
/// continuous spinner, since compaction resolves on its own. Held still under
/// `accessibilityReduceMotion`. Shared by the Mac app and Supacode Remote (iOS).
struct CompactingPulse: ViewModifier {
  let isActive: Bool
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  private enum Phase: CaseIterable {
    case rest
    case contract
    case shiverLeft
    case shiverRight
    case release

    var scale: CGFloat {
      switch self {
      case .rest, .release: 1
      case .contract, .shiverLeft, .shiverRight: 0.78
      }
    }

    var angle: Angle {
      switch self {
      case .shiverLeft: .degrees(-10)
      case .shiverRight: .degrees(10)
      case .rest, .contract, .release: .zero
      }
    }

    /// The animation that runs INTO this phase. `rest` changes nothing, so its
    /// duration is the gap between pulses.
    var animation: Animation {
      switch self {
      case .rest: .linear(duration: 2.4)
      case .contract: .spring(duration: 0.7)
      case .shiverLeft, .shiverRight: .easeInOut(duration: 0.3)
      case .release: .spring(duration: 0.9)
      }
    }
  }

  func body(content: Content) -> some View {
    if isActive, !reduceMotion {
      PhaseAnimator(Phase.allCases) { phase in
        content
          .scaleEffect(phase.scale)
          .rotationEffect(phase.angle)
      } animation: { phase in
        phase.animation
      }
    } else {
      content
    }
  }
}
