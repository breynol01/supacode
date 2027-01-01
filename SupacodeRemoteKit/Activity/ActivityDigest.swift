import Foundation

/// Fork (activity log): turns a window of `ActivityEvent`s, plus the crash and
/// unclean-exit reports the phones upload, into the short list of things worth
/// a look. It prints exceptions, not activity: a quiet day is a short digest.
public struct ActivityDigest: Equatable, Sendable {
  /// A crash, hang or unclean-exit file a device uploaded.
  public struct Report: Equatable, Sendable {
    public var source: String
    public var name: String
    public var modified: Date

    public init(source: String, name: String, modified: Date) {
      self.source = source
      self.name = name
      self.modified = modified
    }

    /// The time in a name like `unclean-exit-2026-12-05T012611Z-4AFE.txt`
    /// (`DiagnosticsStore.timestampedName` on the phone).
    public static func date(fromName name: String) -> Date? {
      guard let match = name.firstMatch(of: /(\d{4})-(\d{2})-(\d{2})T(\d{2})(\d{2})(\d{2})Z/) else { return nil }
      let text = "\(match.1)-\(match.2)-\(match.3)T\(match.4):\(match.5):\(match.6)Z"
      return try? Date(text, strategy: .iso8601)
    }

    /// `unclean-exit`, `crash`, `hang` or `diagnostic`, from the file name.
    public var kind: String {
      for kind in ["unclean-exit", "crash", "hang"] where name.hasPrefix(kind) { return kind }
      return "diagnostic"
    }

    /// Written by a simulator install (`DiagnosticsStore.uncleanExitReportPrefix`);
    /// Xcode kills those to relaunch, so they stay out of the digest.
    public var isSimulator: Bool { name.contains("-simulator-") }
  }

  /// Warnings, errors and failed outcomes that read the same once ids, numbers
  /// and paths are masked.
  public struct Problem: Equatable, Sendable {
    /// Short stable id of `signature`, for deduping issues across days.
    public var id: String
    public var signature: String
    public var level: ActivityEvent.Level
    public var count: Int
    public var sources: [String]
    public var firstSeen: Date
    public var lastSeen: Date
    public var sample: String
    /// Not seen before the window.
    public var isNew: Bool
  }

  public struct Slow: Equatable, Sendable {
    public var event: String
    public var count: Int
    public var p50Ms: Int
    public var p95Ms: Int
    public var maxMs: Int
    /// The p95 before the window, when there was enough history.
    public var baselineP95Ms: Int?
  }

  /// One action repeated quickly: a sign it didn't do what was wanted.
  public struct Storm: Equatable, Sendable {
    public var event: String
    public var source: String
    public var count: Int
    public var start: Date
    /// The short surface ID the repeats share, when the event carries one.
    public var surface: String?
  }

  /// Fork (remote hardening): a main-thread stall the Mac watchdog saw (#99).
  public struct Stall: Equatable, Sendable {
    public var start: Date
    /// Nil when no recovery was logged in the window (still stuck, or killed).
    public var durationMs: Int?
    /// The `sample` capture folder, when one was taken.
    public var capture: String?

    public init(start: Date, durationMs: Int?, capture: String?) {
      self.start = start
      self.durationMs = durationMs
      self.capture = capture
    }
  }

  public var window: DateInterval
  /// Fork (remote hardening): stalls, Mac heartbeat gaps over `heartbeatGap`,
  /// and launches that ran an older build than the one installed (#99, #105).
  public var stalls: [Stall] = []
  public var heartbeatGaps: [DateInterval] = []
  public var staleBuilds: [ActivityEvent] = []
  public var eventCounts: [String: Int]
  public var sources: [String]
  public var problems: [Problem]
  public var reports: [Report]
  public var slow: [Slow]
  public var storms: [Storm]
  /// Feature events seen before the window but not in it.
  public var quiet: [String]
  /// The most used feature events in the window.
  public var topEvents: [(String, Int)]

  public static func == (lhs: ActivityDigest, rhs: ActivityDigest) -> Bool {
    lhs.window == rhs.window && lhs.eventCounts == rhs.eventCounts && lhs.sources == rhs.sources
      && lhs.problems == rhs.problems && lhs.reports == rhs.reports && lhs.slow == rhs.slow
      && lhs.storms == rhs.storms && lhs.quiet == rhs.quiet && lhs.stalls == rhs.stalls
      && lhs.heartbeatGaps == rhs.heartbeatGaps && lhs.staleBuilds == rhs.staleBuilds
      && lhs.topEvents.map(\.0) == rhs.topEvents.map(\.0) && lhs.topEvents.map(\.1) == rhs.topEvents.map(\.1)
  }

  // MARK: Thresholds.

  /// Repeats of one action within `stormInterval` that count as a storm.
  public static let stormCount = 3
  public static let stormInterval: TimeInterval = 30
  /// A p95 at or over this is slow whatever the history says.
  public static let slowMs = 5_000
  /// A p95 this many times the baseline is slow.
  public static let slowdownFactor = 2.0
  static let minimumSamples = 3
  /// Heartbeats come every 15 min; a gap past this means the app wasn't
  /// running, was stuck, or the Mac slept.
  public static let heartbeatGap: TimeInterval = 30 * 60
  public static let heartbeatEvent = "heartbeat"

  /// Set to "true" on a timed event whose duration includes time the app spent
  /// suspended, so it stays out of the latency percentiles (#116).
  public static let spannedBackgroundAttribute = "spanned_background"

  /// Events that repeat by design, so they never count as a storm.
  public static let stormExempt: Set<String> = [
    ActivityEvent.logEvent, "app_launched", "connect", heartbeatEvent, "cli_query_slow", "cli_query_abandoned",
    "remote_snapshot_served_stale", "cli_step_slow",
    // A multi-question prompt records one per question, then one for Submit.
    "choice_answered",
  ]

  // MARK: Building.

  /// `events` may include history before the window; it serves as the
  /// baseline for "new" problems, slowdowns and quiet features.
  public init(events: [ActivityEvent], reports: [Report], window: DateInterval) {
    self.window = window
    let inWindow = events.filter { window.contains($0.timestamp) }.sorted { $0.timestamp < $1.timestamp }
    let before = events.filter { $0.timestamp < window.start }

    var counts: [String: Int] = [:]
    for event in inWindow { counts[event.event, default: 0] += 1 }
    eventCounts = counts
    sources = Array(Set(inWindow.map(\.source))).sorted()
    self.reports = reports.filter { window.contains($0.modified) && !$0.isSimulator }.sorted { $0.modified < $1.modified }
    problems = Self.findProblems(inWindow: inWindow, before: before)
    slow = Self.findSlow(inWindow: inWindow, before: before)
    storms = Self.findStorms(inWindow)
    stalls = Self.findStalls(inWindow)
    heartbeatGaps = Self.findHeartbeatGaps(inWindow)
    staleBuilds = inWindow.filter { $0.event == "app_build_stale" }

    let features = inWindow.filter { $0.event != ActivityEvent.logEvent }
    let usedNow = Set(features.map(\.event))
    quiet = Array(
      Set(before.filter { $0.event != ActivityEvent.logEvent }.map(\.event)).subtracting(usedNow)
    ).sorted()
    var featureCounts: [String: Int] = [:]
    for event in features { featureCounts[event.event, default: 0] += 1 }
    topEvents = Array(
      featureCounts.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }
        .prefix(10)
        .map { ($0.key, $0.value) })
  }

  public var isQuiet: Bool {
    problems.isEmpty && reports.isEmpty && slow.isEmpty && storms.isEmpty && stalls.isEmpty
      && heartbeatGaps.isEmpty && staleBuilds.isEmpty
  }

  /// How far out of order a stall's events may be logged and still be joined:
  /// builds before #171 launched `sample` ahead of the stall's log line, so the
  /// recovery could get in first and the sample could start after it.
  static let stallEventSlack: TimeInterval = 10

  /// Pairs each `main_thread_stall` with its recovery: the next one, or one
  /// logged just before it that covers the same span (#171).
  private static func findStalls(_ events: [ActivityEvent]) -> [Stall] {
    var result: [Stall] = []
    /// When the last entry came from a recovery with no open stall: its time.
    var unmatchedRecoveryAt: Date?
    for event in events where event.source == "mac" {
      switch event.event {
      case "main_thread_stall":
        let start = event.attributes["started_at"].flatMap { try? Date($0, strategy: .iso8601) } ?? event.timestamp
        if let recoveredAt = unmatchedRecoveryAt, let last = result.indices.last,
          event.timestamp.timeIntervalSince(recoveredAt) <= stallEventSlack,
          // `started_at` has whole seconds, and ran late by the sample launch.
          start >= result[last].start.addingTimeInterval(-1), start <= recoveredAt
        {
          result[last].capture = event.attributes["capture"]
        } else {
          result.append(Stall(start: start, durationMs: nil, capture: event.attributes["capture"]))
        }
        unmatchedRecoveryAt = nil
      case "main_thread_stall_sampled":
        // Sampled after the stall was logged: at its start (#171), or late,
        // past the rate limit (#114). A short stall may have recovered already.
        guard let last = result.indices.last, result[last].capture == nil else { continue }
        let stall = result[last]
        let recoveredAt = stall.durationMs.map { stall.start.addingTimeInterval(Double($0) / 1000) }
        if recoveredAt.map({ event.timestamp.timeIntervalSince($0) <= stallEventSlack }) ?? true {
          result[last].capture = event.attributes["capture"]
        }
      case "main_thread_stall_recovered":
        if let index = result.lastIndex(where: { $0.durationMs == nil }) {
          result[index].durationMs = event.durationMs
          unmatchedRecoveryAt = nil
        } else {
          // Its stall began before the window, or is logged next (#171).
          let start = event.timestamp.addingTimeInterval(-Double(event.durationMs ?? 0) / 1000)
          result.append(Stall(start: start, durationMs: event.durationMs, capture: nil))
          unmatchedRecoveryAt = event.timestamp
        }
      default:
        continue
      }
    }
    return result
  }

  /// Gaps between consecutive Mac heartbeats. Only between two of them: before
  /// the first and after the last, the build may simply predate heartbeats.
  private static func findHeartbeatGaps(_ events: [ActivityEvent]) -> [DateInterval] {
    let beats = events.filter { $0.source == "mac" && $0.event == heartbeatEvent }.map(\.timestamp)
    return zip(beats, beats.dropFirst()).compactMap { earlier, later in
      later.timeIntervalSince(earlier) > heartbeatGap ? DateInterval(start: earlier, end: later) : nil
    }
  }

  /// Events the reports section already covers.
  static let reportedElsewhere: Set<String> = ["unclean_exit", "app_build_stale"]

  private static func isProblem(_ event: ActivityEvent) -> Bool {
    !reportedElsewhere.contains(event.event) && (event.level >= .warning || event.outcome == .failed)
  }

  /// What a problem is, with the parts that vary masked.
  public static func signature(of event: ActivityEvent) -> String {
    let head = event.event == ActivityEvent.logEvent ? "[\(event.category ?? "log")]" : event.event
    let detail = mask(event.message ?? event.attributes["error"] ?? "")
    return detail.isEmpty ? head : "\(head) \(detail)"
  }

  /// Masks pointers, `NSError` `UserInfo` blocks, UUIDs, long hex, paths, quoted text and numbers.
  /// An error's `Code=` survives, so the signature keys on the error kind.
  public static func mask(_ text: String) -> String {
    var masked = text
    masked.replace(/0x[0-9A-Fa-f]+/, with: "<ptr>")
    masked = collapseUserInfo(masked)
    masked.replace(/[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}/, with: "<id>")
    masked = maskPaths(masked)
    masked.replace(/"[^"]*"/, with: "\"…\"")
    masked.replace(/'[^']*'/, with: "'…'")
    masked.replace(/\b[0-9a-f]{7,}\b/, with: "<hex>")
    masked.replace(/(Code=-?)?\d+(\.\d+)?/) { match in match.output.1 == nil ? "<n>" : String(match.output.0) }
    return masked
  }

  /// Replaces each `UserInfo={…}` with `<userinfo>`. Braces nest, and a block cut off by the
  /// message cap has no closing brace, so it runs to the end.
  private static func collapseUserInfo(_ text: String) -> String {
    var result = ""
    var rest = text[...]
    while let open = rest.firstRange(of: "UserInfo={") {
      result += rest[..<open.lowerBound]
      result += "<userinfo>"
      var depth = 0
      var end = rest.endIndex
      for index in rest[open.lowerBound...].indices {
        if rest[index] == "{" {
          depth += 1
        } else if rest[index] == "}" {
          depth -= 1
          if depth == 0 {
            end = rest.index(after: index)
            break
          }
        }
      }
      rest = rest[end...]
    }
    result += rest
    return result
  }

  /// Masks paths only. A folder name may hold spaces, so a path that starts a word and ends in `/:`,
  /// or in `/.` at the end of a sentence, is taken whole (#137); a space before `/` or `~` starts the next path instead.
  static func maskPaths(_ text: String) -> String {
    var masked = text
    masked.replace(/(^|\s)(?:~|\/)(?:[^\s'":,)]|[ ](?![\/~]))*\/(:|\.(?=\s|$))/) { "\($0.1)<path>\($0.2)" }
    masked.replace(/(~|\/)[^\s'":,)]+/, with: "<path>")
    return masked
  }

  /// FNV-1a, 32 bits: stable across runs and platforms, unlike `hashValue`.
  public static func id(of signature: String) -> String {
    var hash: UInt32 = 2_166_136_261
    for byte in signature.utf8 {
      hash ^= UInt32(byte)
      hash = hash &* 16_777_619
    }
    return String(format: "%08x", hash)
  }

  private static func findProblems(inWindow: [ActivityEvent], before: [ActivityEvent]) -> [Problem] {
    let known = Set(before.filter(isProblem).map(signature(of:)))
    var bySignature: [String: Problem] = [:]
    for event in inWindow where isProblem(event) {
      let signature = signature(of: event)
      let level = max(event.level, event.outcome == .failed ? .warning : .info)
      if var problem = bySignature[signature] {
        problem.count += 1
        problem.level = max(problem.level, level)
        problem.lastSeen = event.timestamp
        if !problem.sources.contains(event.source) { problem.sources.append(event.source) }
        bySignature[signature] = problem
      } else {
        bySignature[signature] = Problem(
          id: id(of: signature),
          signature: signature,
          level: level,
          count: 1,
          sources: [event.source],
          firstSeen: event.timestamp,
          lastSeen: event.timestamp,
          sample: event.message ?? event.attributes["error"] ?? event.event,
          isNew: !known.contains(signature)
        )
      }
    }
    // New first, then errors before warnings, then the most frequent.
    return bySignature.values.sorted {
      if $0.isNew != $1.isNew { return $0.isNew }
      if $0.level != $1.level { return $0.level > $1.level }
      if $0.count != $1.count { return $0.count > $1.count }
      return $0.signature < $1.signature
    }
  }

  private static func percentile(_ sorted: [Int], _ fraction: Double) -> Int {
    guard !sorted.isEmpty else { return 0 }
    let index = Int((Double(sorted.count - 1) * fraction).rounded(.up))
    return sorted[min(index, sorted.count - 1)]
  }

  private static func findSlow(inWindow: [ActivityEvent], before: [ActivityEvent]) -> [Slow] {
    func durations(_ events: [ActivityEvent]) -> [String: [Int]] {
      var result: [String: [Int]] = [:]
      for event in events {
        guard let duration = event.durationMs, event.outcome != .failed,
          event.attributes[spannedBackgroundAttribute] != "true"
        else { continue }
        result[event.event, default: []].append(duration)
      }
      return result.mapValues { $0.sorted() }
    }
    let baseline = durations(before)
    var result: [Slow] = []
    for (event, values) in durations(inWindow) where values.count >= minimumSamples {
      let p95 = percentile(values, 0.95)
      let history = baseline[event] ?? []
      let baselineP95 = history.count >= minimumSamples ? percentile(history, 0.95) : nil
      let slowedDown = baselineP95.map { Double(p95) >= Double(max($0, 1)) * slowdownFactor && p95 >= 1_000 } ?? false
      guard p95 >= slowMs || slowedDown else { continue }
      result.append(
        Slow(
          event: event, count: values.count, p50Ms: percentile(values, 0.5), p95Ms: p95,
          maxMs: values.last ?? p95, baselineP95Ms: baselineP95))
    }
    return result.sorted { $0.p95Ms > $1.p95Ms }
  }

  /// Events that name a `surface` group per surface: repeats on one tab are
  /// friction, the same action across several tabs is normal use.
  private static func findStorms(_ events: [ActivityEvent]) -> [Storm] {
    var bySource: [String: [ActivityEvent]] = [:]
    for event in events where !stormExempt.contains(event.event) {
      bySource["\(event.source)|\(event.event)|\(event.attributes["surface"] ?? "")", default: []].append(event)
    }
    var result: [Storm] = []
    for group in bySource.values {
      var start = 0
      var index = 0
      while index < group.count {
        while group[index].timestamp.timeIntervalSince(group[start].timestamp) > stormInterval { start += 1 }
        if index - start + 1 >= stormCount {
          // Extend the run as far as it goes, then report it once.
          var end = index
          while end + 1 < group.count,
            group[end + 1].timestamp.timeIntervalSince(group[end].timestamp) <= stormInterval
          {
            end += 1
          }
          let first = group[start]
          result.append(
            Storm(
              event: first.event, source: first.source, count: end - start + 1, start: first.timestamp,
              surface: first.attributes["surface"]))
          index = end + 1
          start = index
          continue
        }
        index += 1
      }
    }
    return result.sorted { $0.start < $1.start }
  }

  // MARK: Rendering.

  /// Bullets only, for a person or an agent to read.
  public func markdown(timeZone: TimeZone = .current) -> String {
    var time = Date.FormatStyle(date: .abbreviated, time: .shortened)
    time.timeZone = timeZone
    var lines: [String] = []
    let total = eventCounts.values.reduce(0, +)
    lines.append(
      "# Supacode activity digest: \(window.start.formatted(time)) to \(window.end.formatted(time))")
    lines.append("")
    lines.append(
      "- \(total) events from \(sources.isEmpty ? "no sources" : sources.joined(separator: ", "))")
    if isQuiet { lines.append("- Nothing needs a look.") }

    if !problems.isEmpty {
      lines.append("")
      lines.append("## Problems")
      for problem in problems {
        let tag = problem.isNew ? "NEW " : ""
        let seen =
          problem.count == 1
          ? "at \(problem.firstSeen.formatted(time))"
          : "\(problem.firstSeen.formatted(time)) to \(problem.lastSeen.formatted(time))"
        lines.append(
          "- \(tag)\(problem.level.rawValue) ×\(problem.count) [sig:\(problem.id)] \(problem.signature)"
            + " (\(problem.sources.joined(separator: ", ")); \(seen))")
        if problem.sample != problem.signature {
          lines.append("  - e.g. \(problem.sample)")
        }
      }
    }

    if !reports.isEmpty {
      lines.append("")
      lines.append("## Crashes and unclean exits")
      // One line per device and kind; a day of reinstalls can leave dozens.
      var groups: [String: [Report]] = [:]
      for report in reports { groups["\(report.source)|\(report.kind)", default: []].append(report) }
      for group in groups.values.sorted(by: { ($0.last?.modified ?? .distantPast) > ($1.last?.modified ?? .distantPast) }) {
        guard let latest = group.last else { continue }
        lines.append(
          "- \(latest.kind) ×\(group.count) on \(latest.source), latest \(latest.modified.formatted(time)): \(latest.name)")
      }
    }

    if !slow.isEmpty {
      lines.append("")
      lines.append("## Slow")
      for entry in slow {
        let baseline = entry.baselineP95Ms.map { ", was p95 \($0) ms" } ?? ""
        lines.append(
          "- \(entry.event): p50 \(entry.p50Ms) ms, p95 \(entry.p95Ms) ms, max \(entry.maxMs) ms"
            + " over \(entry.count)\(baseline)")
      }
    }

    if !stalls.isEmpty || !heartbeatGaps.isEmpty || !staleBuilds.isEmpty {
      lines.append("")
      lines.append("## Mac app health")
      for stall in stalls {
        let length = stall.durationMs.map { "\($0 / 1000) s" } ?? "no recovery logged"
        let capture = stall.capture.map { "; sample in \($0)" } ?? ""
        lines.append("- Main thread stalled at \(stall.start.formatted(time)), \(length)\(capture)")
      }
      for gap in heartbeatGaps {
        lines.append(
          "- No heartbeat from \(gap.start.formatted(time)) to \(gap.end.formatted(time))"
            + " (\(Int(gap.duration / 60)) min): app stuck, not running, or the Mac asleep")
      }
      for stale in staleBuilds {
        let running = stale.attributes["running_build"] ?? "?"
        let installed = stale.attributes["installed_build"] ?? "?"
        // Fork rebuilds keep upstream's version, so equal strings are not a false alarm (#171).
        let rebuiltAt = stale.attributes["installed_at"].flatMap { try? Date($0, strategy: .iso8601) }
        if running == installed, let rebuiltAt {
          lines.append(
            "- Stale build at \(stale.timestamp.formatted(time)): same version, rebuilt at"
              + " \(rebuiltAt.formatted(time)) (\(running))")
        } else {
          lines.append(
            "- Stale build at \(stale.timestamp.formatted(time)): running \(running), installed \(installed)")
        }
      }
    }

    if !storms.isEmpty {
      lines.append("")
      lines.append("## Repeated quickly (friction?)")
      for storm in storms {
        let surface = storm.surface.map { " (surface \($0))" } ?? ""
        lines.append(
          "- \(storm.event) ×\(storm.count) within \(Int(Self.stormInterval)) s on \(storm.source)"
            + " at \(storm.start.formatted(time))\(surface)")
      }
    }

    if !topEvents.isEmpty {
      lines.append("")
      lines.append("## Most used")
      lines.append("- " + topEvents.map { "\($0.0) ×\($0.1)" }.joined(separator: ", "))
    }

    if !quiet.isEmpty {
      lines.append("")
      lines.append("## Not used in this window (used before)")
      lines.append("- " + quiet.joined(separator: ", "))
    }
    return lines.joined(separator: "\n") + "\n"
  }
}
