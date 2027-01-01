import AppKit
import CoreGraphics
import Foundation
import SupacodeRemoteKit
import SupacodeSettingsShared
import Synchronization

/// Fork (remote hardening): decides, from ping/pong times alone, when the main
/// thread is stalled and when it recovered (#99). Pure, so tests drive it with
/// made-up instants. `SuspendingClock` instants: time asleep is not a stall.
nonisolated struct StallDetector: Equatable, Sendable {
  typealias Instant = SuspendingClock.Instant

  enum Action: Equatable, Sendable {
    /// Post a ping to the main queue, stamped with `now`.
    case sendPing
    /// The outstanding ping has waited past the threshold. `capture` is
    /// whether a `sample` may be taken (rate-limited).
    case stallStarted(waited: Duration, capture: Bool)
    /// A stall that started without a sample is still going past
    /// `longStallThreshold`: take one now, whatever the rate limit says.
    case longStallCapture(waited: Duration)
    case recovered(duration: Duration)
  }

  var threshold: Duration = .seconds(5)
  var captureInterval: Duration = .seconds(10 * 60)
  var longStallThreshold: Duration = .seconds(10)
  /// Whether the stall in progress already has a sample.
  private var stallCaptured = false
  private(set) var outstandingSince: Instant?
  private(set) var stallStartedAt: Instant?
  private(set) var lastCaptureAt: Instant?
  /// The last answered ping's round trip.
  private(set) var lastLatency: Duration?

  /// Every second on the watchdog thread.
  mutating func tick(now: Instant) -> [Action] {
    guard let outstandingSince else {
      self.outstandingSince = now
      return [.sendPing]
    }
    let waited = outstandingSince.duration(to: now)
    guard stallStartedAt == nil else {
      guard !stallCaptured, waited > longStallThreshold else { return [] }
      stallCaptured = true
      return [.longStallCapture(waited: waited)]
    }
    guard waited > threshold else { return [] }
    stallStartedAt = outstandingSince
    let capture = lastCaptureAt.map { $0.duration(to: now) >= captureInterval } ?? true
    if capture { lastCaptureAt = now }
    stallCaptured = capture
    return [.stallStarted(waited: waited, capture: capture)]
  }

  /// The main queue ran the ping sent at `sentAt`.
  mutating func pong(sentAt: Instant, now: Instant) -> [Action] {
    guard sentAt == outstandingSince else { return [] }
    outstandingSince = nil
    lastLatency = sentAt.duration(to: now)
    guard let started = stallStartedAt else { return [] }
    stallStartedAt = nil
    return [.recovered(duration: started.duration(to: now))]
  }
}

/// Fork (remote hardening): whether the app answering the CLI is the build on
/// disk (#105). After an install the old process kept running for a day while
/// the phone drove the new CLI.
nonisolated struct BuildStamp: Equatable, Sendable {
  var version: String
  var build: String
  /// The executable's modification time.
  var executableModified: Date?

  /// The app bundle as it is on disk now, not as it was loaded.
  static func onDisk(bundleURL: URL) -> BuildStamp? {
    let info = bundleURL.appending(path: "Contents/Info.plist")
    guard let data = try? Data(contentsOf: info),
      let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
    else { return nil }
    let executable = (plist["CFBundleExecutable"] as? String).map {
      bundleURL.appending(path: "Contents/MacOS/\($0)")
    }
    let modified = executable.flatMap {
      (try? FileManager.default.attributesOfItem(atPath: $0.path(percentEncoded: false)))?[.modificationDate] as? Date
    }
    return BuildStamp(
      version: plist["CFBundleShortVersionString"] as? String ?? "",
      build: plist["CFBundleVersion"] as? String ?? "",
      executableModified: modified)
  }

  /// The installed copy replaced the running one: a different build, or the
  /// same version string rebuilt (fork builds keep upstream's version) after
  /// this process started.
  static func isStale(running: BuildStamp, installed: BuildStamp, processStarted: Date) -> Bool {
    if running.version != installed.version || running.build != installed.build { return true }
    guard let modified = installed.executableModified else { return false }
    return modified > processStarted.addingTimeInterval(1)
  }
}

/// Fork (remote hardening): writes the watchdog's stall events from one
/// serial queue, each stamped with the time it was detected, so a recovery
/// can never be logged ahead of its stall and a slow `sample` launch cannot
/// delay the stall's own line (#171). `enqueue` only queues: neither the log
/// write nor the launch may add to a stall.
nonisolated final class StallEventLog: Sendable {
  typealias Record = @Sendable (_ event: String, _ properties: [String: Any], _ timestamp: Date) -> Void

  private let queue = DispatchQueue(
    label: "app.supabit.supacode.main-thread-watchdog.events", qos: .userInitiated)
  private let record: Record
  /// Starts a `sample` and returns its folder, or nil when it could not.
  private let sample: @Sendable () -> URL?

  init(record: @escaping Record, sample: @escaping @Sendable () -> URL?) {
    self.record = record
    self.sample = sample
  }

  func enqueue(_ actions: [StallDetector.Action], detectedAt: Date) {
    for action in actions where action != .sendPing {
      queue.async { [self] in log(action, detectedAt: detectedAt) }
    }
  }

  /// Returns once everything queued so far is written.
  func flush() {
    queue.sync {}
  }

  private func log(_ action: StallDetector.Action, detectedAt: Date) {
    switch action {
    case .sendPing:
      break
    case .stallStarted(let waited, let capture):
      record(
        "main_thread_stall",
        [
          "waited_ms": Self.milliseconds(waited),
          "started_at": detectedAt.addingTimeInterval(-Self.seconds(waited)).ISO8601Format(),
        ],
        detectedAt)
      if capture { logSample(waited: waited) }
    case .longStallCapture(let waited):
      logSample(waited: waited)
    case .recovered(let duration):
      record("main_thread_stall_recovered", ["duration_ms": Self.milliseconds(duration)], detectedAt)
    }
  }

  private func logSample(waited: Duration) {
    guard let folder = sample() else { return }
    record(
      "main_thread_stall_sampled",
      ["waited_ms": Self.milliseconds(waited), "capture": folder.path(percentEncoded: false)],
      Date())
  }

  static func milliseconds(_ duration: Duration) -> Int {
    Int(seconds(duration) * 1000)
  }

  private static func seconds(_ duration: Duration) -> TimeInterval {
    let parts = duration.components
    return TimeInterval(parts.seconds) + TimeInterval(parts.attoseconds) / 1e18
  }
}

/// Fork (remote hardening): a background thread that pings the main queue
/// every second. A ping unanswered for 5 s logs `main_thread_stall`, then
/// takes one `sample` of the process into `~/Library/Logs/Supacode/hangs/` (at
/// most one per 10 min, plus one for any unsampled stall that passes 10 s,
/// #114) and logs its folder as `main_thread_stall_sampled`; the answer logs
/// `main_thread_stall_recovered` (#99). Those events carry the time they were
/// detected and are written from one serial queue, so a recovery can never
/// be logged ahead of its stall (#171). Every
/// 15 min it logs a `heartbeat`, and once per launch `app_build_stale` when
/// the app on disk is newer than this process (#105).
///
/// Runs only where the activity log does (Release builds, or with
/// `SUPACODE_ACTIVITY_LOG_DIR`).
nonisolated final class MainThreadWatchdog: Sendable {
  static let shared = MainThreadWatchdog()

  static let heartbeatInterval: Duration = .seconds(15 * 60)

  private struct State {
    var detector = StallDetector()
    var started = false
    var lastHeartbeat: SuspendingClock.Instant?
    var reportedStaleBuild = false
    /// Read on the main thread inside each ping.
    var windowVisible: Bool?
  }

  private let state = Mutex(State())
  private let events = StallEventLog(
    record: { ActivityLog.capture($0, $1, at: $2) },
    sample: { MainThreadWatchdog.captureSample() })
  private let clock = SuspendingClock()
  private let processStarted = Date()
  private let runningBuild: BuildStamp

  private init() {
    let info = Bundle.main.infoDictionary ?? [:]
    runningBuild = BuildStamp(
      version: info["CFBundleShortVersionString"] as? String ?? "",
      build: info["CFBundleVersion"] as? String ?? "",
      executableModified: nil)
  }

  func start() {
    guard ActivityLog.shared != nil else { return }
    let alreadyStarted = state.withLock { state in
      defer { state.started = true }
      return state.started
    }
    guard !alreadyStarted else { return }
    let thread = Thread { [self] in
      while true {
        Thread.sleep(forTimeInterval: 1)
        tick()
      }
    }
    thread.name = "supacode.main-thread-watchdog"
    // It does almost nothing per tick, and is needed most when the Mac is busy (#171).
    thread.qualityOfService = .userInitiated
    thread.start()
  }

  private func tick() {
    let now = clock.now
    let (sendPing, heartbeatDue) = state.withLock { state in
      let actions = state.detector.tick(now: now)
      enqueue(actions)
      let due = state.lastHeartbeat.map { $0.duration(to: now) >= Self.heartbeatInterval } ?? true
      if due { state.lastHeartbeat = now }
      return (actions.contains(.sendPing), due)
    }
    if sendPing { ping(sentAt: now) }
    if heartbeatDue { writeHeartbeat() }
  }

  private func ping(sentAt: SuspendingClock.Instant) {
    DispatchQueue.main.async { [self] in
      let visible = MainActor.assumeIsolated {
        NSApp?.windows.contains { $0.isVisible && $0.occlusionState.contains(.visible) }
      }
      let now = clock.now
      state.withLock { state in
        state.windowVisible = visible
        enqueue(state.detector.pong(sentAt: sentAt, now: now))
      }
    }
  }

  /// Call with `state` locked, so events queue in the order the detector
  /// produced them.
  private func enqueue(_ actions: [StallDetector.Action]) {
    events.enqueue(actions, detectedAt: Date())
  }

  /// `sample <pid> 5` into a new `hangs/<timestamp>/` folder, asynchronously.
  private static func captureSample() -> URL? {
    guard let logs = ActivityLog.shared?.directory else { return nil }
    let stamp = Date().ISO8601Format(.iso8601.year().month().day().time(includingFractionalSeconds: false))
      .replacing(":", with: "")
    let folder = logs.appending(path: "hangs/\(stamp)", directoryHint: .isDirectory)
    do {
      try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
      let process = Process()
      process.executableURL = URL(filePath: "/usr/bin/sample")
      process.arguments = [
        String(ProcessInfo.processInfo.processIdentifier), "5", "-file",
        folder.appending(path: "sample.txt").path(percentEncoded: false),
      ]
      process.standardOutput = FileHandle.nullDevice
      process.standardError = FileHandle.nullDevice
      try process.run()
      return folder
    } catch {
      ActivityLog.log(.warning, category: "Watchdog", message: "sample capture failed: \(error.localizedDescription)")
      return nil
    }
  }

  private func writeHeartbeat() {
    let (latency, visible, reportedStale) = state.withLock {
      ($0.detector.lastLatency, $0.windowVisible, $0.reportedStaleBuild)
    }
    var properties: [String: Any] = [
      "display_asleep": CGDisplayIsAsleep(CGMainDisplayID()) != 0,
      "screen_locked": Self.screenLocked(),
      "running_build": "\(runningBuild.version) (\(runningBuild.build))",
    ]
    if let latency { properties["ping_ms"] = StallEventLog.milliseconds(latency) }
    if let visible { properties["window_visible"] = visible }
    let installed = BuildStamp.onDisk(bundleURL: Bundle.main.bundleURL)
    if let installed {
      properties["installed_build"] = "\(installed.version) (\(installed.build))"
    }
    ActivityLog.capture("heartbeat", properties)

    guard !reportedStale, let installed,
      BuildStamp.isStale(running: runningBuild, installed: installed, processStarted: processStarted)
    else { return }
    state.withLock { $0.reportedStaleBuild = true }
    var stale: [String: Any] = [
      "running_build": "\(runningBuild.version) (\(runningBuild.build))",
      "installed_build": "\(installed.version) (\(installed.build))",
      "level": "warning",
      "message": "The installed app is newer than the running one; quit and reopen Supacode.",
    ]
    if let modified = installed.executableModified { stale["installed_at"] = modified.ISO8601Format() }
    ActivityLog.capture("app_build_stale", stale)
  }

  private static func screenLocked() -> Bool {
    guard let session = CGSessionCopyCurrentDictionary() as? [String: Any] else { return false }
    return (session["CGSSessionScreenIsLocked"] as? Bool) ?? false
  }
}
