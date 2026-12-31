import Foundation

/// Fork (activity log): appends `ActivityEvent`s as JSON lines to one file per
/// UTC day, `activity-YYYY-MM-DD.jsonl`, and deletes days past the retention.
///
/// Writes run on a private serial queue, so `record` is cheap and safe from any
/// thread. Two guards keep a runaway loop from filling the disk: a repeat of
/// the same event and message more than `burstLimit` times in a minute is
/// dropped (one line notes how many), and a day stops growing at `maxBytesPerDay`.
public final class ActivityLogWriter: @unchecked Sendable {
  public let directory: URL
  public let source: String
  public let retentionDays: Int
  public let maxBytesPerDay: Int
  public let burstLimit: Int

  private let queue = DispatchQueue(label: "app.supabit.supacode.activity-log")
  private let encoder = ActivityEvent.encoder()
  // Guarded by `queue`.
  private var prunedDay: String?
  private var bursts: [String: Burst] = [:]

  private struct Burst {
    var windowStart: Date
    var count: Int
  }

  public init(
    directory: URL,
    source: String,
    retentionDays: Int = 14,
    maxBytesPerDay: Int = 20 * 1024 * 1024,
    burstLimit: Int = 30
  ) {
    self.directory = directory
    self.source = source
    self.retentionDays = retentionDays
    self.maxBytesPerDay = maxBytesPerDay
    self.burstLimit = burstLimit
  }

  /// Records `event`, stamping this writer's source on it.
  public func record(_ event: ActivityEvent) {
    var event = event
    event.source = source
    queue.async { [self] in write(event) }
  }

  public func log(_ level: ActivityEvent.Level, category: String, message: String) {
    record(.log(level, category: category, message: message, source: source))
  }

  /// Waits for queued writes; for tests and before reading or shipping the files.
  public func flush() {
    queue.sync {}
  }

  /// This writer's day files, oldest first.
  public func files() -> [URL] {
    flush()
    return Self.files(in: directory)
  }

  // MARK: Files.

  public static let filePrefix = "activity-"
  public static let fileExtension = "jsonl"

  private static let dayStyle = Date.ISO8601FormatStyle(timeZone: .gmt).year().month().day()

  /// `2026-12-16` for any time on that UTC day.
  public static func day(of date: Date) -> String {
    date.formatted(dayStyle)
  }

  public static func fileName(forDay day: String) -> String {
    "\(filePrefix)\(day).\(fileExtension)"
  }

  /// The day a file name holds, or nil when it isn't an activity file.
  public static func day(ofFileName name: String) -> String? {
    guard name.hasPrefix(filePrefix), name.hasSuffix(".\(fileExtension)") else { return nil }
    let day = name.dropFirst(filePrefix.count).dropLast(fileExtension.count + 1)
    return day.count == 10 ? String(day) : nil
  }

  /// Activity files directly inside `directory`, oldest first.
  public static func files(in directory: URL) -> [URL] {
    let contents = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
    return contents.filter { day(ofFileName: $0.lastPathComponent) != nil }
      .sorted { $0.lastPathComponent < $1.lastPathComponent }
  }

  // MARK: Writing (on `queue`).

  private func write(_ event: ActivityEvent) {
    guard admit(event) else { return }
    append(event)
  }

  private func append(_ event: ActivityEvent) {
    let day = Self.day(of: event.timestamp)
    let manager = FileManager.default
    try? manager.createDirectory(at: directory, withIntermediateDirectories: true)
    if prunedDay != day {
      prunedDay = day
      prune(today: day)
    }
    let url = directory.appending(path: Self.fileName(forDay: day))
    if let size = try? manager.attributesOfItem(atPath: url.path)[.size] as? Int, size >= maxBytesPerDay {
      return
    }
    guard var line = try? encoder.encode(event) else { return }
    line.append(UInt8(ascii: "\n"))
    guard let handle = try? FileHandle(forWritingTo: url) else {
      try? line.write(to: url)
      return
    }
    defer { try? handle.close() }
    _ = try? handle.seekToEnd()
    try? handle.write(contentsOf: line)
  }

  /// False when the same event and message already repeated `burstLimit`
  /// times this minute. The first event of the next window notes the drops.
  private func admit(_ event: ActivityEvent) -> Bool {
    let key = "\(event.event)|\(event.category ?? "")|\(event.message ?? "")"
    let now = event.timestamp
    guard var burst = bursts[key], now.timeIntervalSince(burst.windowStart) < 60 else {
      if let previous = bursts[key], previous.count > burstLimit {
        append(
          .log(
            .warning, category: "activity",
            message: "dropped \(previous.count - burstLimit) repeats of \(event.event): \(event.message ?? "")",
            source: source, timestamp: now))
      }
      bursts[key] = Burst(windowStart: now, count: 1)
      if bursts.count > 2000 { bursts = bursts.filter { now.timeIntervalSince($0.value.windowStart) < 60 } }
      return true
    }
    burst.count += 1
    bursts[key] = burst
    return burst.count <= burstLimit
  }

  private func prune(today: String) {
    // UTC days have no DST, so whole days of seconds land on midnight.
    guard let todayDate = try? Date(today, strategy: Self.dayStyle) else { return }
    let cutoffDay = Self.day(of: todayDate.addingTimeInterval(-Double(retentionDays) * 86_400))
    for url in Self.files(in: directory) {
      guard let day = Self.day(ofFileName: url.lastPathComponent), day < cutoffDay else { continue }
      try? FileManager.default.removeItem(at: url)
    }
  }
}
