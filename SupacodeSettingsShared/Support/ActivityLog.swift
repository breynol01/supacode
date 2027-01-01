import Foundation
import SupacodeRemoteKit

/// Fork (activity log): the Mac app's activity trail, read back by
/// `supacode logs digest`. Analytics events (`AnalyticsClient.capture`) and
/// `SupaLogger` warnings and errors land here, locally, whether or not PostHog
/// is configured.
///
/// Files: `~/Library/Logs/Supacode/activity-YYYY-MM-DD.jsonl`, 14 days.
/// Release builds only, so Debug runs from worktrees don't mix into the
/// installed app's record; `SUPACODE_ACTIVITY_LOG_DIR` turns it on anywhere
/// (and moves it), for QA. Test runs never write unless that is set.
public nonisolated enum ActivityLog {
  public static let source = "mac"

  public static let shared: ActivityLogWriter? = makeShared(environment: ProcessInfo.processInfo.environment)

  /// `~/Library/Logs/Supacode`.
  public static var defaultDirectory: URL {
    URL.homeDirectory.appending(path: "Library/Logs/Supacode", directoryHint: .isDirectory)
  }

  public static func makeShared(environment: [String: String]) -> ActivityLogWriter? {
    if let override = environment["SUPACODE_ACTIVITY_LOG_DIR"], !override.isEmpty {
      return ActivityLogWriter(directory: URL(filePath: override, directoryHint: .isDirectory), source: source)
    }
    #if DEBUG
      return nil
    #else
      guard environment["XCTestConfigurationFilePath"] == nil else { return nil }
      return ActivityLogWriter(directory: defaultDirectory, source: source)
    #endif
  }

  /// Records an analytics-style event; see `ActivityEvent.fromProperties`.
  public static func capture(_ event: String, _ properties: [String: Any]? = nil, at timestamp: Date = Date()) {
    guard let shared else { return }
    shared.record(.fromProperties(event, properties: properties, source: source, timestamp: timestamp))
  }

  public static func log(_ level: ActivityEvent.Level, category: String, message: String) {
    shared?.log(level, category: category, message: message)
  }
}
