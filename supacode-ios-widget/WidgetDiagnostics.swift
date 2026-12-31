import Foundation
import OSLog
import SupacodeRemoteKit

/// Stands in for the app's `DiagnosticsStore`, which the shared SSH files log
/// through: the widget can't ship files to the Mac, so it logs to the system.
enum DiagnosticsStore {
  private static let logger = Logger(subsystem: "app.supabit.supacode.remote", category: "widget")

  static func log(_ category: String, _ message: String, level: ActivityEvent.Level = .info) {
    logger.info("[\(category, privacy: .public)] \(message, privacy: .public)")
  }

  static func event(
    _ name: String,
    outcome: ActivityEvent.Outcome? = nil,
    duration: Duration? = nil,
    message: String? = nil,
    attributes: [String: String] = [:]
  ) {
    logger.info(
      "\(name, privacy: .public) \(outcome?.rawValue ?? "", privacy: .public) \(message ?? "", privacy: .public)")
  }
}

/// Stands in for the app's `ActivityRecorder`, which `RemoteConnection` reports
/// its dials through: here an event goes to the system log like the rest.
nonisolated struct ActivityRecorder: Sendable {
  static let liveValue = ActivityRecorder()

  func callAsFunction(
    _ name: String,
    outcome: ActivityEvent.Outcome? = nil,
    duration: Duration? = nil,
    message: String? = nil,
    attributes: [String: String] = [:]
  ) {
    DiagnosticsStore.event(name, outcome: outcome, duration: duration, message: message, attributes: attributes)
  }
}

extension WidgetFetchRecord {
  /// What this process uses now, as the system's limit counts it, and its most.
  static func megabytes() -> (now: Double, peak: Double) {
    var info = task_vm_info_data_t()
    var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
    let result = withUnsafeMutablePointer(to: &info) {
      $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
        task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
      }
    }
    guard result == KERN_SUCCESS else { return (0, 0) }
    return (Double(info.phys_footprint) / 1_048_576, Double(info.ledger_phys_footprint_peak) / 1_048_576)
  }
}
