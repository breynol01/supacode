import Foundation
import SupacodeRemoteKit
import Synchronization

/// Fork (remote widget): when each tab's agent entered its current state, for
/// the widget's "waiting 4m". In memory: unknown again after a relaunch.
nonisolated struct RemoteActivityClock: Equatable, Sendable {
  struct Entry: Equatable, Sendable {
    var state: WidgetSummary.State
    /// Nil for the first state seen, which may have begun before the launch.
    var since: Date?
  }

  private(set) var entries: [UUID: Entry] = [:]

  /// Whether the state changed, and so whether the widget is out of date.
  mutating func record(surfaceID: UUID, activity: RemoteAgent.Activity?, now: Date) -> Bool {
    let state = activity.map(WidgetSummary.State.init)
    guard entries[surfaceID]?.state != state else { return false }
    let since = entries[surfaceID] == nil ? nil : now
    entries[surfaceID] = state.map { Entry(state: $0, since: since) }
    return true
  }

  private static let shared = Mutex(RemoteActivityClock())

  static func recordShared(surfaceID: UUID, activity: RemoteAgent.Activity?, now: Date) -> Bool {
    shared.withLock { $0.record(surfaceID: surfaceID, activity: activity, now: now) }
  }

  static var sharedSince: [UUID: Date] {
    shared.withLock { $0.entries.compactMapValues(\.since) }
  }
}
