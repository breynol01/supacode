import Foundation

/// Fork (activity log): one thing that happened in Supacode or Supacode Remote,
/// written as one JSON line so a daily digest (`supacode logs digest`) can
/// read a day of use back and point at what went wrong.
///
/// Events record actions and outcomes, never content: no terminal output,
/// prompts, file contents or tokens. Paths and branch names are fine, because
/// the files never leave the Mac.
public struct ActivityEvent: Codable, Equatable, Sendable {
  public enum Level: String, Codable, Sendable, Comparable {
    case info
    case warning
    case error

    private var rank: Int {
      switch self {
      case .info: 0
      case .warning: 1
      case .error: 2
      }
    }

    public static func < (lhs: Level, rhs: Level) -> Bool { lhs.rank < rhs.rank }
  }

  public enum Outcome: String, Codable, Sendable {
    case ok
    case failed
    case cancelled
  }

  /// The event name for a `SupaLogger` / breadcrumb line.
  public static let logEvent = "log"

  public var timestamp: Date
  /// Where it happened: `mac`, or an iOS device's folder name (`iPhone-07CCFA`).
  public var source: String
  /// A stable snake_case name, such as `worktree_created`.
  public var event: String
  public var level: Level
  public var outcome: Outcome?
  public var durationMs: Int?
  /// The logger category, for `log` events.
  public var category: String?
  /// A short message, for `log` events and failures. Capped at `maxMessageLength`.
  public var message: String?
  public var attributes: [String: String]

  public static let maxMessageLength = 400
  public static let maxAttributeLength = 200

  public init(
    timestamp: Date = Date(),
    source: String,
    event: String,
    level: Level = .info,
    outcome: Outcome? = nil,
    durationMs: Int? = nil,
    category: String? = nil,
    message: String? = nil,
    attributes: [String: String] = [:]
  ) {
    self.timestamp = timestamp
    self.source = source
    self.event = event
    self.level = level
    self.outcome = outcome
    self.durationMs = durationMs
    self.category = category
    self.message = message.map { Self.cap($0, Self.maxMessageLength) }
    self.attributes = attributes.mapValues { Self.cap($0, Self.maxAttributeLength) }
  }

  /// A `log` event from a logger line.
  public static func log(
    _ level: Level, category: String, message: String, source: String, timestamp: Date = Date()
  ) -> ActivityEvent {
    let short = shortenedCommandFailure(message)
    // A path's length must not decide where a long message is cut, or one error splits into many signatures.
    return ActivityEvent(
      timestamp: timestamp, source: source, event: logEvent, level: level, category: category,
      message: short.count > maxMessageLength ? ActivityDigest.maskPaths(short) : short)
  }

  static let commandFailedMarker = "Command failed: "
  static let maxCommandStderrLength = 200

  /// Reduces a `ShellClientError` description to the program, its subcommand
  /// and the start of stderr (#137). The full command comes first and can
  /// outrun the cap on its own, which hid stderr and made the cut point (and
  /// so the digest signature) depend on the length of the path before it.
  /// Dropping the arguments also keeps query text out of the log.
  static func shortenedCommandFailure(_ message: String) -> String {
    guard let marker = message.firstRange(of: commandFailedMarker) else { return message }
    var head = String(message[..<marker.lowerBound])
    var rest = String(message[marker.upperBound...])
    // Interpolating an enum case prints its payload debug-escaped: `commandFailed("…\nstderr:\n…")`.
    if head.hasSuffix("(\""), rest.hasSuffix("\")") {
      head = String(head.dropLast(2)) + ": "
      rest = String(rest.dropLast(2)).replacing("\\n", with: "\n").replacing("\\\"", with: "\"")
    }
    let stdout = rest.firstRange(of: "\nstdout:\n")
    let stderr = rest.firstRange(of: "\nstderr:\n")
    var command = rest[..<(stdout?.lowerBound ?? stderr?.lowerBound ?? rest.endIndex)]
    // `ShellClient.runLogin` wraps the program in a login shell that execs it from `$@`.
    for exec in ["exec \"${__supacode_login_argv[@]}\" -- ", "exec $argv -- "] {
      guard let wrapper = command.firstRange(of: exec) else { continue }
      command = command[wrapper.upperBound...]
      break
    }
    let words = command.split(separator: " ")
    guard let program = words.first, program.hasPrefix("/"), let name = program.split(separator: "/").last
    else { return message }
    let subcommand = words.dropFirst().prefix(2).prefix { $0.wholeMatch(of: /[a-z][a-z0-9-]*/) != nil }
    var short = head + commandFailedMarker + ([name] + Array(subcommand)).joined(separator: " ")
    let errorText = stderr.map { rest[$0.upperBound...].trimmingCharacters(in: .whitespacesAndNewlines) } ?? ""
    if !errorText.isEmpty { short += "; stderr: " + String(errorText.prefix(maxCommandStderrLength)) }
    return short
  }

  /// A surface in the 8-character form the Mac's `agent_session_started`
  /// uses, so one tab's events line up across devices without naming it.
  public static func shortID(_ id: String) -> String {
    String(id.prefix(8)).uppercased()
  }

  /// Builds an event from analytics-style properties: `outcome`, `duration_ms`,
  /// `level` and `message` fill their fields, the rest become attributes.
  public static func fromProperties(
    _ name: String, properties: [String: Any]?, source: String, timestamp: Date = Date()
  ) -> ActivityEvent {
    var attributes: [String: String] = [:]
    var outcome: Outcome?
    var durationMs: Int?
    var level: Level?
    var message: String?
    for (key, value) in properties ?? [:] {
      let text = String(describing: value)
      switch key {
      case "outcome": outcome = Outcome(rawValue: text)
      case "duration_ms": durationMs = (value as? Int) ?? Int(text)
      case "level": level = Level(rawValue: text)
      case "message": message = text
      default: attributes[key] = text
      }
    }
    return ActivityEvent(
      timestamp: timestamp,
      source: source,
      event: name,
      level: level ?? (outcome == .failed ? .warning : .info),
      outcome: outcome,
      durationMs: durationMs,
      message: message,
      attributes: attributes
    )
  }

  private static func cap(_ text: String, _ limit: Int) -> String {
    let flattened = text.replacing("\n", with: " ")
    guard flattened.count > limit else { return flattened }
    return String(flattened.prefix(limit)) + "…"
  }

  enum CodingKeys: String, CodingKey {
    case timestamp = "ts"
    case source
    case event
    case level
    case outcome
    case durationMs = "duration_ms"
    case category
    case message
    case attributes = "attrs"
  }

  public init(from decoder: any Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    timestamp = try container.decode(Date.self, forKey: .timestamp)
    source = try container.decode(String.self, forKey: .source)
    event = try container.decode(String.self, forKey: .event)
    level = try container.decodeIfPresent(Level.self, forKey: .level) ?? .info
    outcome = try container.decodeIfPresent(Outcome.self, forKey: .outcome)
    durationMs = try container.decodeIfPresent(Int.self, forKey: .durationMs)
    category = try container.decodeIfPresent(String.self, forKey: .category)
    message = try container.decodeIfPresent(String.self, forKey: .message)
    attributes = try container.decodeIfPresent([String: String].self, forKey: .attributes) ?? [:]
  }

  public func encode(to encoder: any Encoder) throws {
    var container = encoder.container(keyedBy: CodingKeys.self)
    try container.encode(timestamp, forKey: .timestamp)
    try container.encode(source, forKey: .source)
    try container.encode(event, forKey: .event)
    try container.encode(level, forKey: .level)
    try container.encodeIfPresent(outcome, forKey: .outcome)
    try container.encodeIfPresent(durationMs, forKey: .durationMs)
    try container.encodeIfPresent(category, forKey: .category)
    try container.encodeIfPresent(message, forKey: .message)
    if !attributes.isEmpty { try container.encode(attributes, forKey: .attributes) }
  }

  // MARK: JSON lines.

  /// `2026-12-16T17:08:37.123Z`.
  public static let timestampStyle = Date.ISO8601FormatStyle(includingFractionalSeconds: true)

  public static func encoder() -> JSONEncoder {
    let encoder = JSONEncoder()
    encoder.dateEncodingStrategy = .custom { date, encoder in
      var container = encoder.singleValueContainer()
      try container.encode(date.formatted(timestampStyle))
    }
    encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
    return encoder
  }

  public static func decoder() -> JSONDecoder {
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .custom { decoder in
      let text = try decoder.singleValueContainer().decode(String.self)
      if let date = try? Date(text, strategy: timestampStyle) { return date }
      if let date = try? Date(text, strategy: .iso8601) { return date }
      throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "Bad date \(text)"))
    }
    return decoder
  }

  /// Parses a JSON-lines file, skipping lines that don't decode (a torn write).
  public static func parse(lines data: Data) -> [ActivityEvent] {
    let decoder = decoder()
    return data.split(separator: UInt8(ascii: "\n")).compactMap { line in
      try? decoder.decode(ActivityEvent.self, from: Data(line))
    }
  }
}
