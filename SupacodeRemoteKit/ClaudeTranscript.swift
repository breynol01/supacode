import Foundation

// MARK: - Wire.

/// `supacode remote claude --surface <id>` output: the Claude Code session in a
/// tab. `lines` are pre-filtered transcript lines; `screen` is the tab's
/// visible text (the live mode and choice prompts aren't in the transcript).
public struct ClaudeSessionResponse: Codable, Equatable, Sendable {
  public var sessionID: String?
  public var status: String?
  public var offset: Int?
  public var lines: [ClaudeTranscriptLine]?
  public var screen: [String]?

  public init(
    sessionID: String? = nil,
    status: String? = nil,
    offset: Int? = nil,
    lines: [ClaudeTranscriptLine]? = nil,
    screen: [String]? = nil
  ) {
    self.sessionID = sessionID
    self.status = status
    self.offset = offset
    self.lines = lines
    self.screen = screen
  }
}

/// One transcript line, after the CLI's filter (see `ClaudeTranscriptReader`).
public struct ClaudeTranscriptLine: Codable, Equatable, Sendable {
  public var type: String
  public var uuid: String?
  public var subtype: String?
  public var permissionMode: String?
  public var aiTitle: String?
  public var message: Message?

  public init(
    type: String,
    uuid: String? = nil,
    subtype: String? = nil,
    permissionMode: String? = nil,
    aiTitle: String? = nil,
    message: Message? = nil
  ) {
    self.type = type
    self.uuid = uuid
    self.subtype = subtype
    self.permissionMode = permissionMode
    self.aiTitle = aiTitle
    self.message = message
  }

  public struct Message: Codable, Equatable, Sendable {
    public var id: String?
    public var role: String?
    public var model: String?
    public var content: Content?

    public init(id: String? = nil, role: String? = nil, model: String? = nil, content: Content? = nil) {
      self.id = id
      self.role = role
      self.model = model
      self.content = content
    }
  }

  /// A user prompt is a plain string; everything else is a block list.
  public enum Content: Codable, Equatable, Sendable {
    case text(String)
    case blocks([Block])

    public init(from decoder: any Decoder) throws {
      let container = try decoder.singleValueContainer()
      if let text = try? container.decode(String.self) {
        self = .text(text)
      } else {
        self = .blocks(try container.decode([Block].self))
      }
    }

    public func encode(to encoder: any Encoder) throws {
      var container = encoder.singleValueContainer()
      switch self {
      case .text(let text): try container.encode(text)
      case .blocks(let blocks): try container.encode(blocks)
      }
    }
  }

  public struct Block: Codable, Equatable, Sendable {
    public var type: String
    public var text: String?
    public var id: String?
    public var name: String?
    public var input: JSONValue?
    public var toolUseID: String?
    public var content: String?
    public var isError: Bool?

    enum CodingKeys: String, CodingKey {
      case type, text, id, name, input, content
      case toolUseID = "tool_use_id"
      case isError = "is_error"
    }

    public init(
      type: String,
      text: String? = nil,
      id: String? = nil,
      name: String? = nil,
      input: JSONValue? = nil,
      toolUseID: String? = nil,
      content: String? = nil,
      isError: Bool? = nil
    ) {
      self.type = type
      self.text = text
      self.id = id
      self.name = name
      self.input = input
      self.toolUseID = toolUseID
      self.content = content
      self.isError = isError
    }
  }
}

/// Minimal JSON tree for tool inputs, whose shape varies by tool.
public enum JSONValue: Codable, Equatable, Sendable {
  case string(String)
  case number(Double)
  case bool(Bool)
  case object([String: JSONValue])
  case array([JSONValue])
  case null

  public init(from decoder: any Decoder) throws {
    let container = try decoder.singleValueContainer()
    if container.decodeNil() {
      self = .null
    } else if let value = try? container.decode(Bool.self) {
      self = .bool(value)
    } else if let value = try? container.decode(Double.self) {
      self = .number(value)
    } else if let value = try? container.decode(String.self) {
      self = .string(value)
    } else if let value = try? container.decode([JSONValue].self) {
      self = .array(value)
    } else {
      self = .object(try container.decode([String: JSONValue].self))
    }
  }

  public func encode(to encoder: any Encoder) throws {
    var container = encoder.singleValueContainer()
    switch self {
    case .string(let value): try container.encode(value)
    case .number(let value): try container.encode(value)
    case .bool(let value): try container.encode(value)
    case .object(let value): try container.encode(value)
    case .array(let value): try container.encode(value)
    case .null: try container.encodeNil()
    }
  }

  public subscript(key: String) -> JSONValue? {
    if case .object(let object) = self { return object[key] }
    return nil
  }

  public var stringValue: String? {
    if case .string(let value) = self { return value }
    return nil
  }
}

// MARK: - Chat model.

/// One row of the phone's chat view.
public enum ClaudeChatItem: Equatable, Identifiable, Sendable {
  case user(id: String, text: String)
  case assistant(id: String, text: String)
  case tool(ClaudeToolCall)
  case note(id: String, text: String)
  case compacted(id: String)

  public var id: String {
    switch self {
    case .user(let id, _), .assistant(let id, _), .note(let id, _), .compacted(let id): id
    case .tool(let call): call.id
    }
  }
}

public struct ClaudeToolCall: Equatable, Identifiable, Sendable {
  public enum Status: Equatable, Sendable {
    case running
    case succeeded
    case failed
  }

  public var id: String
  public var name: String
  public var summary: String
  public var status: Status
  public var result: String?

  public init(id: String, name: String, summary: String, status: Status, result: String? = nil) {
    self.id = id
    self.name = name
    self.summary = summary
    self.status = status
    self.result = result
  }
}

/// The session as the phone renders it, built incrementally from transcript lines.
public struct ClaudeTranscript: Equatable, Sendable {
  public private(set) var items: [ClaudeChatItem] = []
  public private(set) var model: String?
  public private(set) var permissionMode: String?
  public private(set) var title: String?
  private var toolIndex: [String: Int] = [:]
  private var assistantIndex: [String: Int] = [:]

  public init() {}

  public mutating func append(_ lines: [ClaudeTranscriptLine]) {
    for line in lines { append(line) }
  }

  /// Text of the newest user prompt, to retire an optimistic bubble.
  public var lastUserText: String? {
    for item in items.reversed() {
      if case .user(_, let text) = item { return text }
    }
    return nil
  }

  private mutating func append(_ line: ClaudeTranscriptLine) {
    switch line.type {
    case "permission-mode":
      permissionMode = line.permissionMode ?? permissionMode
    case "ai-title":
      title = line.aiTitle ?? title
    case "system" where line.subtype == "compact_boundary":
      items.append(.compacted(id: line.uuid ?? "compact-\(items.count)"))
    case "user":
      appendUser(line)
    case "assistant":
      appendAssistant(line)
    default:
      break
    }
  }

  private mutating func appendUser(_ line: ClaudeTranscriptLine) {
    let id = line.uuid ?? "user-\(items.count)"
    switch line.message?.content {
    case .text(let text):
      if let shown = Self.displayPrompt(text) { items.append(shown.isNote ? .note(id: id, text: shown.text) : .user(id: id, text: shown.text)) }
    case .blocks(let blocks):
      for block in blocks {
        switch block.type {
        case "tool_result":
          guard let toolID = block.toolUseID, let index = toolIndex[toolID], case .tool(var call) = items[index] else {
            continue
          }
          call.status = block.isError == true ? .failed : .succeeded
          call.result = block.content
          items[index] = .tool(call)
        case "text":
          if let text = block.text, let shown = Self.displayPrompt(text) {
            items.append(shown.isNote ? .note(id: id, text: shown.text) : .user(id: id, text: shown.text))
          }
        default:
          break
        }
      }
    case nil:
      break
    }
  }

  private mutating func appendAssistant(_ line: ClaudeTranscriptLine) {
    if let model = line.message?.model, !model.hasPrefix("<") { self.model = model }
    guard case .blocks(let blocks) = line.message?.content else { return }
    let messageID = line.message?.id ?? line.uuid ?? "assistant-\(items.count)"
    for block in blocks {
      switch block.type {
      case "text":
        guard let text = block.text?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { continue }
        // Claude writes one block per line; consecutive text blocks of one
        // message read as one reply.
        if let index = assistantIndex[messageID], index == items.count - 1, case .assistant(let id, let existing) = items[index] {
          items[index] = .assistant(id: id, text: existing + "\n\n" + text)
        } else {
          assistantIndex[messageID] = items.count
          items.append(.assistant(id: line.uuid ?? "\(messageID)-\(items.count)", text: text))
        }
      case "tool_use":
        guard let toolID = block.id else { continue }
        let name = block.name ?? "Tool"
        toolIndex[toolID] = items.count
        items.append(.tool(ClaudeToolCall(id: toolID, name: name, summary: Self.summary(name: name, input: block.input), status: .running)))
      default:
        break
      }
    }
  }

  /// One-line description of a tool call.
  static func summary(name: String, input: JSONValue?) -> String {
    func string(_ key: String) -> String? { input?[key]?.stringValue }
    let value: String? =
      switch name {
      case "Bash": string("description") ?? string("command")
      case "Read", "Write", "Edit", "MultiEdit", "NotebookEdit":
        string("file_path").map { ($0 as NSString).lastPathComponent }
      case "Grep", "Glob": string("pattern")
      case "WebFetch": string("url")
      case "WebSearch": string("query")
      case "Task", "Agent": string("description")
      case "AskUserQuestion": input?["questions"].flatMap { Self.firstQuestion($0) }
      default: nil
      }
    return (value ?? "").replacingOccurrences(of: "\n", with: " ")
  }

  private static func firstQuestion(_ value: JSONValue) -> String? {
    if case .array(let questions) = value { return questions.first?["question"]?.stringValue }
    return nil
  }

  /// Slash commands and interruptions arrive as tagged prompt text.
  static func displayPrompt(_ text: String) -> (text: String, isNote: Bool)? {
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return nil }
    if trimmed.hasPrefix("<local-command") || trimmed.hasPrefix("<system-reminder") { return nil }
    if let name = tag("command-name", in: trimmed) {
      let args = tag("command-args", in: trimmed) ?? ""
      return ((args.isEmpty ? name : "\(name) \(args)"), true)
    }
    if trimmed.hasPrefix("[Request interrupted") { return ("Interrupted", true) }
    return (trimmed, false)
  }

  private static func tag(_ name: String, in text: String) -> String? {
    guard let open = text.range(of: "<\(name)>"), let close = text.range(of: "</\(name)>", range: open.upperBound..<text.endIndex)
    else { return nil }
    return String(text[open.upperBound..<close.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
  }
}

// MARK: - Screen.

/// Claude Code's permission modes, as its footer names them.
public enum ClaudeMode: String, CaseIterable, Equatable, Sendable {
  case manual
  case acceptEdits
  case plan
  case auto
  case bypass

  public var label: String {
    switch self {
    case .manual: "Ask"
    case .acceptEdits: "Accept edits"
    case .plan: "Plan"
    case .auto: "Auto"
    case .bypass: "Bypass"
    }
  }

  /// Footer text Claude Code prints for the mode.
  var footer: String {
    switch self {
    case .manual: "manual mode on"
    case .acceptEdits: "accept edits on"
    case .plan: "plan mode on"
    case .auto: "auto mode on"
    case .bypass: "bypass permissions on"
    }
  }

  /// Transcript `permission-mode` values.
  public init?(transcriptValue: String) {
    switch transcriptValue {
    case "default": self = .manual
    case "acceptEdits": self = .acceptEdits
    case "plan": self = .plan
    case "auto": self = .auto
    case "bypassPermissions": self = .bypass
    default: return nil
    }
  }
}

/// What the tab's screen says right now.
public struct ClaudeScreen: Equatable, Sendable {
  public struct Choice: Equatable, Identifiable, Sendable {
    public var number: Int
    public var label: String
    public var id: Int { number }

    public init(number: Int, label: String) {
      self.number = number
      self.label = label
    }
  }

  public var mode: ClaudeMode?
  public var isBusy: Bool
  /// A numbered prompt waiting on the user (a question or a permission request).
  public var prompt: String?
  public var choices: [Choice]

  public init(mode: ClaudeMode? = nil, isBusy: Bool = false, prompt: String? = nil, choices: [Choice] = []) {
    self.mode = mode
    self.isBusy = isBusy
    self.prompt = prompt
    self.choices = choices
  }

  public init(lines: [String]) {
    let tail = lines.suffix(30).map { $0.trimmingCharacters(in: .whitespaces) }
    let footer = tail.suffix(4).joined(separator: " ").lowercased()
    mode = ClaudeMode.allCases.first { footer.contains($0.footer) }
    isBusy = tail.suffix(8).contains { $0.lowercased().contains("esc to interrupt") }
    prompt = nil
    choices = []
    let isChoosing = tail.suffix(6).contains {
      let lower = $0.lowercased()
      return lower.contains("esc to cancel") || lower.contains("enter to select") || lower.contains("enter to confirm")
    }
    guard isChoosing else { return }
    var firstChoiceIndex: Int?
    for (index, line) in tail.enumerated() {
      guard let choice = Self.choice(line) else { continue }
      if choices.last.map({ choice.number <= $0.number }) == true {
        // A new list started further down; keep only the last one.
        choices = []
        firstChoiceIndex = nil
      }
      if firstChoiceIndex == nil { firstChoiceIndex = index }
      choices.append(choice)
    }
    if let first = firstChoiceIndex {
      prompt = tail[..<first].reversed().first { line in
        !line.isEmpty && !line.allSatisfy { "─━-═".contains($0) } && Self.choice(line) == nil
      }
    }
  }

  /// `❯ 1. Yes` or `  2. No`; descriptions on following lines are ignored.
  static func choice(_ line: String) -> Choice? {
    var text = Substring(line)
    if text.hasPrefix("❯") { text = text.dropFirst() }
    text = text.drop { $0 == " " }
    guard let dot = text.firstIndex(of: "."), let number = Int(text[..<dot]), (1...9).contains(number) else { return nil }
    let label = text[text.index(after: dot)...].trimmingCharacters(in: .whitespaces)
    guard !label.isEmpty else { return nil }
    return Choice(number: number, label: label)
  }
}
