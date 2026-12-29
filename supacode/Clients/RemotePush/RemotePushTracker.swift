import Foundation
import SupacodeRemoteKit

/// Turns per-surface agent activity updates into push-worthy transitions, and
/// rate-limits pushes per surface so one agent event that arrives both as an
/// OSC 7501 state change and as a terminal notification buzzes the phone once.
///
/// Pure value type: the live `RemotePushClient` owns one; tests drive it directly.
nonisolated struct RemotePushTracker: Equatable, Sendable {
  /// Most urgent activity per surface at the last update; absent = no agent record.
  private(set) var lastActivity: [UUID: RemoteAgent.Activity] = [:]
  private(set) var lastSentAt: [UUID: Date] = [:]

  /// A second push for the same surface inside this window is dropped.
  static let dedupeWindow: TimeInterval = 20

  /// Records `current` for `surfaceID` and returns the push kind its change
  /// warrants, if any.
  mutating func transition(surfaceID: UUID, current: RemoteAgent.Activity?) -> RemotePushPayload.Kind? {
    let previous = lastActivity[surfaceID]
    if let current {
      lastActivity[surfaceID] = current
    } else {
      lastActivity.removeValue(forKey: surfaceID)
    }
    return Self.kind(from: previous, to: current)
  }

  static func kind(from previous: RemoteAgent.Activity?, to current: RemoteAgent.Activity?) -> RemotePushPayload.Kind? {
    if current == .awaitingInput, previous != .awaitingInput { return .awaitingInput }
    if current == .error, previous != .error { return .error }
    let wasWorking = previous == .busy || previous == .compacting
    // Focusing a blocked surface idles it on the Mac; that is not "finished",
    // which is why only a working → idle/gone edge counts.
    if wasWorking, current == .idle || current == nil { return .finished }
    return nil
  }

  /// Claims the per-surface send slot. Pushes without a surface (tests) always pass.
  mutating func claimSend(surfaceID: UUID?, now: Date) -> Bool {
    guard let surfaceID else { return true }
    if let last = lastSentAt[surfaceID], now.timeIntervalSince(last) < Self.dedupeWindow {
      return false
    }
    lastSentAt[surfaceID] = now
    return true
  }

  mutating func forget(surfaceID: UUID) {
    lastActivity.removeValue(forKey: surfaceID)
    lastSentAt.removeValue(forKey: surfaceID)
  }

  /// The most urgent of several agents' activities on one surface.
  static func headline(_ activities: [RemoteAgent.Activity]) -> RemoteAgent.Activity? {
    let order: [RemoteAgent.Activity] = [.awaitingInput, .error, .busy, .compacting, .idle]
    return order.first { activities.contains($0) }
  }
}
