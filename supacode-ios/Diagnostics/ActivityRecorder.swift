import Dependencies
import Foundation
import SupacodeRemoteKit

/// Fork (activity log): how reducers record an action and its outcome, so
/// tests can see what was recorded. Live, it writes through `DiagnosticsStore`.
nonisolated struct ActivityRecorder: Sendable {
  var record: @Sendable (_ event: ActivityEvent) -> Void

  func callAsFunction(
    _ name: String,
    outcome: ActivityEvent.Outcome? = nil,
    duration: Duration? = nil,
    message: String? = nil,
    attributes: [String: String] = [:]
  ) {
    record(
      ActivityEvent(
        source: "ios",
        event: name,
        level: outcome == .failed ? .warning : .info,
        outcome: outcome,
        durationMs: duration.map(DiagnosticsStore.milliseconds),
        message: message,
        attributes: attributes
      ))
  }
}

extension ActivityRecorder: DependencyKey {
  static let liveValue = ActivityRecorder { DiagnosticsStore.activity.record($0) }
  static let testValue = ActivityRecorder { _ in }
}

extension DependencyValues {
  var activityRecorder: ActivityRecorder {
    get { self[ActivityRecorder.self] }
    set { self[ActivityRecorder.self] = newValue }
  }
}
