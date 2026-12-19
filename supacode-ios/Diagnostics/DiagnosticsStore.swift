import Foundation
import MetricKit
import OSLog
import SupacodeRemoteKit
import UIKit

/// What the app keeps so a failure explains itself later: a rotated breadcrumb
/// log, crash and hang reports from MetricKit, and a marker that flags a session
/// that ended without going to the background (a crash or a kill).
///
/// Everything lives in Application Support/Diagnostics. `pending/` holds files
/// not yet sent to the Mac; `DiagnosticsShipper` uploads and deletes them.
nonisolated enum DiagnosticsStore {
  static let logger = Logger(subsystem: "app.supabit.supacode.remote", category: "diagnostics")

  /// Breadcrumbs rotate at this size into `breadcrumbs.1.log`.
  static let maxLogBytes = 256 * 1024

  static var directory: URL {
    let base =
      FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
      ?? FileManager.default.temporaryDirectory
    return base.appending(path: "Diagnostics", directoryHint: .isDirectory)
  }

  static var pendingDirectory: URL { directory.appending(path: "pending", directoryHint: .isDirectory) }
  static var logURL: URL { directory.appending(path: "breadcrumbs.log") }
  static var previousLogURL: URL { directory.appending(path: "breadcrumbs.1.log") }
  private static var runningMarkerURL: URL { directory.appending(path: "session-running") }

  private static let queue = DispatchQueue(label: "app.supabit.supacode.remote.diagnostics")

  /// Version and build, e.g. "1.0 (3) Release".
  static var buildDescription: String {
    let info = Bundle.main.infoDictionary ?? [:]
    let version = info["CFBundleShortVersionString"] as? String ?? "?"
    let build = info["CFBundleVersion"] as? String ?? "?"
    #if DEBUG
      let configuration = "Debug"
    #else
      let configuration = "Release"
    #endif
    return "\(version) (\(build)) \(configuration)"
  }

  // MARK: Breadcrumbs.

  /// Appends one timestamped line. Cheap and thread-safe; never throws.
  /// Fork (activity log): the line also goes to the activity log at `level`.
  static func log(_ category: String, _ message: String, level: ActivityEvent.Level = .info) {
    let line = "\(Date().formatted(.iso8601)) [\(category)] \(message)\n"
    logger.info("[\(category, privacy: .public)] \(message, privacy: .public)")
    queue.async { append(line) }
    activity.log(level, category: category, message: message)
  }

  /// Waits for queued lines; for tests and before reading the log.
  static func flush() {
    queue.sync {}
    activity.flush()
  }

  // MARK: Activity log (fork).

  /// Structured events, one JSON-lines file per day, shipped to the Mac with
  /// the breadcrumbs. The Mac names the source after the device folder.
  static let activity = ActivityLogWriter(
    directory: directory.appending(path: "activity", directoryHint: .isDirectory), source: "ios", retentionDays: 7)

  /// Records one action and how it went. Never pass prompt or file contents.
  /// For code outside reducers; reducers use the `activityRecorder` dependency.
  static func event(
    _ name: String,
    outcome: ActivityEvent.Outcome? = nil,
    duration: Duration? = nil,
    message: String? = nil,
    attributes: [String: String] = [:]
  ) {
    ActivityRecorder.liveValue(name, outcome: outcome, duration: duration, message: message, attributes: attributes)
  }

  static func milliseconds(_ duration: Duration) -> Int {
    let components = duration.components
    return Int(components.seconds) * 1000 + Int(components.attoseconds / 1_000_000_000_000_000)
  }

  /// The activity files the Mac should hold: today's and yesterday's, rolling.
  static func recentActivityFiles() -> [URL] {
    Array(activity.files().suffix(2))
  }

  private static func append(_ line: String) {
    let manager = FileManager.default
    try? manager.createDirectory(at: directory, withIntermediateDirectories: true)
    if let size = try? manager.attributesOfItem(atPath: logURL.path)[.size] as? Int, size > maxLogBytes {
      try? manager.removeItem(at: previousLogURL)
      try? manager.moveItem(at: logURL, to: previousLogURL)
    }
    guard let handle = try? FileHandle(forWritingTo: logURL) else {
      try? Data(line.utf8).write(to: logURL)
      return
    }
    defer { try? handle.close() }
    _ = try? handle.seekToEnd()
    try? handle.write(contentsOf: Data(line.utf8))
  }

  /// The previous and current log, oldest first, capped at `maxBytes` from the end.
  static func breadcrumbs(maxBytes: Int = 128 * 1024) -> Data {
    flush()
    var data = (try? Data(contentsOf: previousLogURL)) ?? Data()
    data.append((try? Data(contentsOf: logURL)) ?? Data())
    return data.count > maxBytes ? data.suffix(maxBytes) : data
  }

  // MARK: Pending files.

  /// Saves a report for the next upload; `name` should be unique (it embeds a date).
  static func savePending(_ data: Data, name: String) {
    queue.async {
      try? FileManager.default.createDirectory(at: pendingDirectory, withIntermediateDirectories: true)
      try? data.write(to: pendingDirectory.appending(path: name), options: .atomic)
    }
  }

  static func pendingFiles() -> [URL] {
    flush()
    let files =
      (try? FileManager.default.contentsOfDirectory(at: pendingDirectory, includingPropertiesForKeys: nil)) ?? []
    return files.filter { !$0.lastPathComponent.hasPrefix(".") }.sorted { $0.lastPathComponent < $1.lastPathComponent }
  }

  static func removePending(_ url: URL) {
    try? FileManager.default.removeItem(at: url)
  }

  /// A file name that sorts by time and can't collide within a process.
  static func timestampedName(_ prefix: String, extension ext: String) -> String {
    let stamp = Date().formatted(.iso8601).replacingOccurrences(of: ":", with: "")
    return "\(prefix)-\(stamp)-\(UUID().uuidString.prefix(4)).\(ext)"
  }

  // MARK: Session marker.

  /// What `session-running` holds. It exists only while the app is active.
  struct SessionMarker: Codable, Equatable {
    var build: String
    var started: String
    /// Nil for a marker an older build wrote as plain text.
    var fingerprint: String?

    var summary: String { "\(build), started \(started)" }

    static func decode(_ data: Data) -> SessionMarker {
      (try? JSONDecoder().decode(SessionMarker.self, from: data))
        ?? SessionMarker(build: String(decoding: data, as: UTF8.self), started: "?", fingerprint: nil)
    }
  }

  enum SessionEnd: Equatable {
    case clean
    /// A new install replaced the running app (Xcode, `make install-ios-device`, an update).
    case reinstall
    case unclean
  }

  /// How the previous session ended. The marker is written when the app
  /// becomes active and removed on background, so one left behind means the
  /// app died while active. A plain-text marker has no fingerprint: only the
  /// install that brought this build can find one, so it reads as a reinstall.
  static func previousSessionEnd(previousMarker: SessionMarker?, currentFingerprint: String) -> SessionEnd {
    guard let previousMarker else { return .clean }
    return previousMarker.fingerprint == currentFingerprint ? .unclean : .reinstall
  }

  /// Changes with every install: the bundle path and the executable's date.
  static var installFingerprint: String {
    let url = Bundle.main.executableURL
    let modified = (try? url?.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
    return "\(url?.path ?? "?")|\(modified?.timeIntervalSince1970 ?? 0)"
  }

  /// The simulator's reports carry this so the Mac's digest can leave them out.
  static var uncleanExitReportPrefix: String {
    #if targetEnvironment(simulator)
      return "unclean-exit-simulator"
    #else
      return "unclean-exit"
    #endif
  }

  /// Call first at launch. Logs and saves a report when the previous session
  /// ended while active without reaching the background.
  static func startSession() {
    let previous = (try? Data(contentsOf: runningMarkerURL)).map(SessionMarker.decode)
    // A launch that never becomes active (prewarm, push, background refresh) must not inherit it.
    markBackground()
    let end = previousSessionEnd(previousMarker: previous, currentFingerprint: installFingerprint)
    if let previous, end == .unclean {
      let report = """
        The previous session ended while the app was in the foreground, without going to the background first. \
        That is a crash, a watchdog kill or a force quit.
        Previous session: \(previous.summary)
        This launch: \(buildDescription), iOS \(UIDeviceInfo.systemVersion)

        Breadcrumbs up to the end of that session:
        \(String(decoding: breadcrumbs(maxBytes: 32 * 1024), as: UTF8.self))
        """
      savePending(Data(report.utf8), name: timestampedName(uncleanExitReportPrefix, extension: "txt"))
      event("unclean_exit", outcome: .failed, message: "previous session: \(previous.summary)")
    }
    event("app_launched", attributes: ["build": buildDescription, "os": UIDeviceInfo.systemVersion])
    log("launch", "\(buildDescription) on \(UIDeviceInfo.model) iOS \(UIDeviceInfo.systemVersion)")
    if end == .reinstall { log("launch", "previous session ended by reinstall") }
  }

  /// Call when the app becomes active, never at launch.
  static func markForeground() {
    let marker = SessionMarker(
      build: buildDescription, started: Date().formatted(.iso8601), fingerprint: installFingerprint)
    guard let data = try? JSONEncoder().encode(marker) else { return }
    try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    try? data.write(to: runningMarkerURL, options: .atomic)
  }

  static func markBackground() {
    try? FileManager.default.removeItem(at: runningMarkerURL)
  }
}

/// Device facts read once on the main actor at launch, for nonisolated logging.
nonisolated enum UIDeviceInfo {
  nonisolated(unsafe) static var model = "iOS device"
  nonisolated(unsafe) static var systemVersion = ProcessInfo.processInfo.operatingSystemVersionString

  /// The Mac-side folder for this device's uploads. Stable per install and
  /// vendor, so two phones' files stay apart.
  nonisolated(unsafe) static var folderName = "iOS-device"

  @MainActor static func capture() {
    model = UIDevice.current.model
    systemVersion = UIDevice.current.systemVersion
    let vendor = UIDevice.current.identifierForVendor?.uuidString.prefix(6) ?? "000000"
    folderName = "\(UIDevice.current.model)-\(vendor)"
  }
}

/// Saves MetricKit crash, hang and exception reports for the next upload.
/// iOS delivers a crash's report on a later launch, so this must be registered
/// early and kept alive for the whole run.
final class MetricKitCollector: NSObject, MXMetricManagerSubscriber, @unchecked Sendable {
  static let shared = MetricKitCollector()

  func start() {
    MXMetricManager.shared.add(self)
    save(MXMetricManager.shared.pastDiagnosticPayloads)
  }

  nonisolated func didReceive(_ payloads: [MXDiagnosticPayload]) {
    save(payloads)
  }

  private static let lastSavedKey = "diagnostics.metrickit.lastSavedEnd"

  /// `pastDiagnosticPayloads` repeats every launch; keep only ones newer than the last saved.
  private nonisolated func save(_ payloads: [MXDiagnosticPayload]) {
    let defaults = UserDefaults.standard
    let lastSaved = defaults.object(forKey: Self.lastSavedKey) as? Date ?? .distantPast
    let fresh = payloads.filter { $0.timeStampEnd > lastSaved }
    if let newest = fresh.map(\.timeStampEnd).max() { defaults.set(newest, forKey: Self.lastSavedKey) }
    for payload in fresh {
      let crashes = payload.crashDiagnostics?.count ?? 0
      let hangs = payload.hangDiagnostics?.count ?? 0
      let prefix = crashes > 0 ? "crash" : hangs > 0 ? "hang" : "diagnostic"
      DiagnosticsStore.log("metrickit", "\(prefix) payload: \(crashes) crash(es), \(hangs) hang(s)")
      DiagnosticsStore.savePending(
        payload.jsonRepresentation(), name: DiagnosticsStore.timestampedName(prefix, extension: "json"))
    }
  }
}
