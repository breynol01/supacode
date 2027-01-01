import Foundation
import SupacodeRemoteKit
import Synchronization

/// Fork (remote widget): when each tab's agent entered its current state, for
/// the widget's "waiting 4m" and its order. Kept across relaunches: agents
/// outlive the app.
nonisolated struct RemoteActivityClock: Equatable, Sendable {
  struct Entry: Codable, Equatable, Sendable {
    var state: WidgetSummary.State
    /// Nil when the state may have begun before anyone was watching.
    var since: Date?
  }

  static let defaultsKey = "remoteActivityClock"
  /// Tabs not seen again within this long are gone for good.
  static let maxAge: TimeInterval = 30 * 24 * 60 * 60

  private(set) var entries: [UUID: Entry] = [:]
  /// What the last run knew about tabs this one hasn't seen yet.
  private var earlier: [UUID: Entry] = [:]

  init() {}

  init(saved: Data?, now: Date) {
    let decoded = saved.flatMap { try? JSONDecoder().decode([UUID: Entry].self, from: $0) } ?? [:]
    earlier = decoded.filter { $0.value.since.map { now.timeIntervalSince($0) < Self.maxAge } ?? false }
  }

  var saved: Data? {
    try? JSONEncoder().encode(earlier.merging(entries) { _, current in current })
  }

  /// Whether the state changed, and so whether the widget is out of date.
  mutating func record(surfaceID: UUID, activity: RemoteAgent.Activity?, now: Date) -> Bool {
    let state = activity.map(WidgetSummary.State.init)
    guard entries[surfaceID]?.state != state else { return false }
    let known = earlier.removeValue(forKey: surfaceID)
    let since: Date? =
      if entries[surfaceID] != nil { now } else if known?.state == state { known?.since } else { nil }
    entries[surfaceID] = state.map { Entry(state: $0, since: since) }
    return true
  }

  private static let shared = Mutex(
    RemoteActivityClock(saved: UserDefaults.standard.data(forKey: defaultsKey), now: Date()))

  static func recordShared(surfaceID: UUID, activity: RemoteAgent.Activity?, now: Date) -> Bool {
    shared.withLock {
      guard $0.record(surfaceID: surfaceID, activity: activity, now: now) else { return false }
      UserDefaults.standard.set($0.saved, forKey: defaultsKey)
      return true
    }
  }

  static var sharedSince: [UUID: Date] {
    shared.withLock { $0.entries.compactMapValues(\.since) }
  }
}
