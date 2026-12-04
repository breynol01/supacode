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
  private(set) var lastSentAt: [SendKey: Date] = [:]

  /// A second push of the same class for the same surface inside this window is dropped.
  static let dedupeWindow: TimeInterval = 20

  /// What a push is about, for deduplication. A permission prompt reaches the Mac twice,
  /// as the agent's `awaitingInput` edge and as Claude Code's terminal notification, so
  /// both are one `attention` event. `finished` and `error` are separate events and
  /// keep their own slots, so a prompt answered quickly can't swallow the `finished`
  /// push that follows it (#14).
  enum SendClass: Hashable, Sendable {
    case attention, finished, error, other
  }

  struct SendKey: Hashable, Sendable {
    var surfaceID: UUID
    var sendClass: SendClass
  }

  static func sendClass(for kind: RemotePushPayload.Kind) -> SendClass {
    switch kind {
    case .awaitingInput, .notification: .attention
    case .finished: .finished
    case .error: .error
    case .test: .other
    }
  }

  /// True when `surfaceID` has a live agent record, so its agent-activity pushes
  /// already cover what the terminal notification would say.
  func hasAgent(surfaceID: UUID) -> Bool {
    lastActivity[surfaceID] != nil
  }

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

  /// Claims the send slot for `kind`'s class on `surfaceID`. Pushes without a surface
  /// (tests) always pass.
  mutating func claimSend(surfaceID: UUID?, kind: RemotePushPayload.Kind, now: Date) -> Bool {
    guard let surfaceID else { return true }
    let key = SendKey(surfaceID: surfaceID, sendClass: Self.sendClass(for: kind))
    if let last = lastSentAt[key], now.timeIntervalSince(last) < Self.dedupeWindow {
      return false
    }
    lastSentAt[key] = now
    return true
  }

  mutating func forget(surfaceID: UUID) {
    lastActivity.removeValue(forKey: surfaceID)
    lastSentAt = lastSentAt.filter { $0.key.surfaceID != surfaceID }
  }

  /// The most urgent of several agents' activities on one surface.
  static func headline(_ activities: [RemoteAgent.Activity]) -> RemoteAgent.Activity? {
    let order: [RemoteAgent.Activity] = [.awaitingInput, .error, .busy, .compacting, .idle]
    return order.first { activities.contains($0) }
  }
}
