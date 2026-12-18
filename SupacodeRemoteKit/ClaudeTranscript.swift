import Foundation

// MARK: - Wire.

/// `supacode remote claude --surface <id>` output: the Claude Code session in a
/// tab. `lines` are pre-filtered transcript lines; `screen` is the tab's
/// visible text (the live mode and choice prompts aren't in the transcript).
/// `plan` is the plan file's Markdown while a plan-approval prompt is on
/// screen; the transcript's `ExitPlanMode` call carries no plan text.
public struct ClaudeSessionResponse: Codable, Equatable, Sendable {
  public var sessionID: String?
  public var status: String?
  public var offset: Int?
  public var lines: [ClaudeTranscriptLine]?
  public var screen: [String]?
  public var plan: String?
  /// Fork (remote send): everything `supacode remote send` put in this tab's
  /// outbox, oldest first. Absent from older Macs.
  public var attachments: [RemoteAttachment]?

  public init(
    sessionID: String? = nil,
    status: String? = nil,
    offset: Int? = nil,
    lines: [ClaudeTranscriptLine]? = nil,
    screen: [String]? = nil,
    plan: String? = nil,
    attachments: [RemoteAttachment]? = nil
  ) {
    self.sessionID = sessionID
    self.status = status
    self.offset = offset
    self.lines = lines
    self.screen = screen
    self.plan = plan
    self.attachments = attachments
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
  /// ISO 8601, on user and assistant lines; places sent attachments in order.
  public var timestamp: String?
  /// The CLI's compact form of an Edit/Write result, on the user line that
  /// carries its `tool_result`. Absent from older Macs.
  public var toolUseResult: ToolUseResult?

  public init(
    type: String,
    uuid: String? = nil,
    subtype: String? = nil,
    permissionMode: String? = nil,
    aiTitle: String? = nil,
    message: Message? = nil,
    timestamp: String? = nil,
    toolUseResult: ToolUseResult? = nil
  ) {
    self.type = type
    self.uuid = uuid
    self.subtype = subtype
    self.permissionMode = permissionMode
    self.aiTitle = aiTitle
    self.message = message
    self.timestamp = timestamp
    self.toolUseResult = toolUseResult
  }

  public struct ToolUseResult: Codable, Equatable, Sendable {
    public var structuredPatch: [ClaudeDiffHunk]?
    /// The CLI cut the patch short.
    public var truncated: Bool?

    public init(structuredPatch: [ClaudeDiffHunk]? = nil, truncated: Bool? = nil) {
      self.structuredPatch = structuredPatch
      self.truncated = truncated
    }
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
  /// Fork (remote send): a file sent from the Mac with `supacode remote send`.
  case attachment(RemoteAttachment)

  public var id: String {
    switch self {
    case .user(let id, _), .assistant(let id, _), .note(let id, _), .compacted(let id): id
    case .tool(let call): call.id
    case .attachment(let attachment): "attachment-\(attachment.id)"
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
  /// `AskUserQuestion`'s questions, with each option's description.
  public var questions: [ClaudeQuestion]
  /// An Edit/Write call's change: the result's patch once it lands, the
  /// call's own old/new text until then (and from older Macs).
  public var diff: [ClaudeDiffHunk]
  public var isDiffTruncated: Bool
  /// `TodoWrite`'s list.
  public var todos: [ClaudeTodo]

  public init(
    id: String,
    name: String,
    summary: String,
    status: Status,
    result: String? = nil,
    questions: [ClaudeQuestion] = [],
    diff: [ClaudeDiffHunk] = [],
    isDiffTruncated: Bool = false,
    todos: [ClaudeTodo] = []
  ) {
    self.id = id
    self.name = name
    self.summary = summary
    self.status = status
    self.result = result
    self.questions = questions
    self.diff = diff
    self.isDiffTruncated = isDiffTruncated
    self.todos = todos
  }

  /// Lines added and removed across the diff.
  public var diffStat: (added: Int, removed: Int) {
    var added = 0
    var removed = 0
    for row in diff.flatMap(\.rows) {
      switch row.kind {
      case .added: added += 1
      case .removed: removed += 1
      case .context: break
      }
    }
    return (added, removed)
  }
}

/// One hunk of a unified diff: `lines` start with `+`, `-` or a space.
public struct ClaudeDiffHunk: Codable, Equatable, Sendable {
  public struct Row: Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
      case context
      case added
      case removed
    }

    public var kind: Kind
    /// Line number in the old file for a removed line, in the new file otherwise.
    public var number: Int?
    public var text: String

    public init(kind: Kind, number: Int?, text: String) {
      self.kind = kind
      self.number = number
      self.text = text
    }
  }

  /// First line in the old and new file; nil when built from a call's input.
  public var oldStart: Int?
  public var newStart: Int?
  public var lines: [String]

  public init(oldStart: Int? = nil, newStart: Int? = nil, lines: [String]) {
    self.oldStart = oldStart
    self.newStart = newStart
    self.lines = lines
  }

  public var rows: [Row] {
    var old = oldStart
    var new = newStart
    var rows: [Row] = []
    for line in lines {
      let text = String(line.dropFirst())
      switch line.first ?? " " {
      case "+":
        rows.append(Row(kind: .added, number: new, text: text))
        new = new.map { $0 + 1 }
      case "-":
        rows.append(Row(kind: .removed, number: old, text: text))
        old = old.map { $0 + 1 }
      case "\\":
        // "\ No newline at end of file".
        continue
      default:
        rows.append(Row(kind: .context, number: new, text: text))
        old = old.map { $0 + 1 }
        new = new.map { $0 + 1 }
      }
    }
    return rows
  }

  static let maxInputLines = 200

  /// The change an Edit/Write call asks for, read from its input: old text
  /// removed, new text added. No line numbers; the result's patch has those.
  static func parse(name: String, input: JSONValue?) -> (hunks: [ClaudeDiffHunk], isTruncated: Bool) {
    var edits: [(old: String, new: String)] = []
    switch name {
    case "Edit":
      edits = [(input?["old_string"]?.stringValue ?? "", input?["new_string"]?.stringValue ?? "")]
    case "MultiEdit":
      if case .array(let list) = input?["edits"] {
        edits = list.map { ($0["old_string"]?.stringValue ?? "", $0["new_string"]?.stringValue ?? "") }
      }
    case "Write":
      edits = [("", input?["content"]?.stringValue ?? "")]
    default:
      break
    }
    var hunks: [ClaudeDiffHunk] = []
    var budget = maxInputLines
    var isTruncated = false
    for edit in edits {
      var lines = split(edit.old).map { "-" + $0 } + split(edit.new).map { "+" + $0 }
      guard !lines.isEmpty else { continue }
      if lines.count > budget {
        lines = Array(lines.prefix(budget))
        isTruncated = true
      }
      budget -= lines.count
      if !lines.isEmpty { hunks.append(ClaudeDiffHunk(lines: lines)) }
    }
    return (hunks, isTruncated)
  }

  private static func split(_ text: String) -> [String] {
    guard !text.isEmpty else { return [] }
    var lines = text.components(separatedBy: "\n")
    if lines.last == "" { lines.removeLast() }
    return lines
  }
}

/// One `TodoWrite` entry.
public struct ClaudeTodo: Equatable, Sendable {
  public enum Status: String, Equatable, Sendable {
    case pending
    case inProgress = "in_progress"
    case completed
  }

  public var content: String
  public var status: Status

  public init(content: String, status: Status) {
    self.content = content
    self.status = status
  }

  static func parse(_ input: JSONValue?) -> [ClaudeTodo] {
    guard case .array(let todos) = input?["todos"] else { return [] }
    return todos.compactMap { value in
      guard let content = value["content"]?.stringValue else { return nil }
      let status = value["status"]?.stringValue.flatMap(Status.init(rawValue:)) ?? .pending
      return ClaudeTodo(content: content, status: status)
    }
  }
}

/// One `AskUserQuestion` question, as Claude wrote it.
public struct ClaudeQuestion: Equatable, Sendable {
  public struct Option: Equatable, Sendable {
    public var label: String
    public var description: String?

    public init(label: String, description: String? = nil) {
      self.label = label
      self.description = description
    }
  }

  public var question: String
  public var options: [Option]

  public init(question: String, options: [Option]) {
    self.question = question
    self.options = options
  }

  static func parse(_ input: JSONValue?) -> [ClaudeQuestion] {
    guard case .array(let questions) = input?["questions"] else { return [] }
    return questions.compactMap { value in
      guard let question = value["question"]?.stringValue else { return nil }
      var options: [Option] = []
      if case .array(let list) = value["options"] {
        options = list.compactMap { option in
          guard let label = option["label"]?.stringValue else { return nil }
          let description = option["description"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines)
          return Option(label: label, description: description?.isEmpty == false ? description : nil)
        }
      }
      return ClaudeQuestion(question: question, options: options)
    }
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
  /// When each item's transcript line was written, by item index; nil when
  /// the line had no timestamp. Kept parallel to `items`.
  private var itemDates: [Date?] = []
  private var attachmentIDs: Set<String> = []

  public init() {}

  public mutating func append(_ lines: [ClaudeTranscriptLine]) {
    for line in lines {
      let date = line.timestamp.flatMap(RemoteAttachment.parseDate)
      let before = items.count
      append(line)
      if items.count > before { itemDates += Array(repeating: date, count: items.count - before) }
    }
  }

  /// Fork (remote send): adds attachments not shown yet. Each lands after the
  /// last transcript item written at or before it was sent, so a fresh load
  /// shows it where it happened; one sent while the phone watches lands at the
  /// end. Items without a time (or attachments without one) go to the end.
  public mutating func merge(_ attachments: [RemoteAttachment]) {
    for attachment in attachments where !attachmentIDs.contains(attachment.id) {
      attachmentIDs.insert(attachment.id)
      var index = items.count
      if let sent = attachment.date, let last = itemDates.lastIndex(where: { $0 != nil }) {
        // Walk back over items written after the attachment was sent.
        var cursor = last
        while cursor >= 0, let date = itemDates[cursor], date > sent { cursor -= 1 }
        if cursor < last { index = cursor + 1 }
      }
      insert(.attachment(attachment), date: attachment.date, at: index)
    }
  }

  /// Inserts one item, keeping the tool and reply indexes pointing at theirs.
  private mutating func insert(_ item: ClaudeChatItem, date: Date?, at index: Int) {
    items.insert(item, at: index)
    itemDates.insert(date, at: index)
    if index < items.count - 1 {
      toolIndex = toolIndex.mapValues { $0 >= index ? $0 + 1 : $0 }
      assistantIndex = assistantIndex.mapValues { $0 >= index ? $0 + 1 : $0 }
    }
  }

  /// Questions of an `AskUserQuestion` call still waiting on an answer.
  public var pendingQuestions: [ClaudeQuestion] {
    for item in items.reversed() {
      if case .tool(let call) = item, call.status == .running, !call.questions.isEmpty { return call.questions }
    }
    return []
  }

  /// How many prompts the transcript shows, typed (`.user`) or slash commands
  /// and interruptions (`.note`). A send is echoed once this grows, whatever
  /// text Claude Code recorded for it.
  public var promptCount: Int {
    items.reduce(0) { count, item in
      switch item {
      case .user, .note: count + 1
      default: count
      }
    }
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
      appendPrompt(text, id: id)
    case .blocks(let blocks):
      for block in blocks {
        switch block.type {
        case "tool_result":
          guard let toolID = block.toolUseID, let index = toolIndex[toolID], case .tool(var call) = items[index] else {
            continue
          }
          call.status = block.isError == true ? .failed : .succeeded
          call.result = block.content
          if let patch = line.toolUseResult?.structuredPatch, !patch.isEmpty {
            call.diff = patch
            call.isDiffTruncated = line.toolUseResult?.truncated == true
          }
          items[index] = .tool(call)
        case "text":
          if let text = block.text { appendPrompt(text, id: id) }
        default:
          break
        }
      }
    case nil:
      break
    }
  }

  /// A typed prompt. Photos Claude Code turned into `[Image #N]` tags show as
  /// a note under the text rather than as the tags themselves (#93).
  private mutating func appendPrompt(_ text: String, id: String) {
    let (rest, photos) = Self.photoTags(in: text)
    if let shown = Self.displayPrompt(rest) {
      items.append(shown.isNote ? .note(id: id, text: shown.text) : .user(id: id, text: shown.text))
    }
    if photos > 0 {
      items.append(.note(id: "\(id)-photos", text: photos == 1 ? "📷 1 photo" : "📷 \(photos) photos"))
    }
  }

  /// Strips `[Image #N]` tags, and the upload's `Attached files:` heading once
  /// nothing is listed under it, and counts the tags.
  static func photoTags(in text: String) -> (text: String, count: Int) {
    let pattern = /\[Image #\d+\]/
    let count = text.matches(of: pattern).count
    guard count > 0 else { return (text, 0) }
    var lines = text.replacing(pattern, with: "").components(separatedBy: "\n")
      .map { $0.trimmingCharacters(in: .whitespaces) }
    while let last = lines.last, last.isEmpty || last == RemoteUpload.marker { lines.removeLast() }
    return (lines.joined(separator: "\n"), count)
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
        if let index = assistantIndex[messageID], index == items.count - 1,
          case .assistant(let id, let existing) = items[index]
        {
          items[index] = .assistant(id: id, text: existing + "\n\n" + text)
        } else {
          assistantIndex[messageID] = items.count
          items.append(.assistant(id: line.uuid ?? "\(messageID)-\(items.count)", text: text))
        }
      case "tool_use":
        guard let toolID = block.id else { continue }
        let name = block.name ?? "Tool"
        toolIndex[toolID] = items.count
        let questions = name == "AskUserQuestion" ? ClaudeQuestion.parse(block.input) : []
        let diff = ClaudeDiffHunk.parse(name: name, input: block.input)
        items.append(
          .tool(
            ClaudeToolCall(
              id: toolID, name: name, summary: Self.summary(name: name, input: block.input), status: .running,
              questions: questions, diff: diff.hunks, isDiffTruncated: diff.isTruncated,
              todos: name == "TodoWrite" ? ClaudeTodo.parse(block.input) : [])))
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
      case "ExitPlanMode": "Plan ready for review"
      case "TodoWrite": todoSummary(ClaudeTodo.parse(input))
      default: nil
      }
    return (value ?? "").replacingOccurrences(of: "\n", with: " ")
  }

  private static func todoSummary(_ todos: [ClaudeTodo]) -> String {
    "\(todos.count(where: { $0.status == .completed })) of \(todos.count) done"
  }

  private static func firstQuestion(_ value: JSONValue) -> String? {
    if case .array(let questions) = value { return questions.first?["question"]?.stringValue }
    return nil
  }

  /// Slash commands and interruptions arrive as tagged prompt text.
  static func displayPrompt(_ text: String) -> (text: String, isNote: Bool)? {
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return nil }
    // Harness-injected turns (command output, reminders, background-task
    // notices) aren't anything the person typed.
    let injected = ["<local-command", "<system-reminder", "<task-notification"]
    if injected.contains(where: trimmed.hasPrefix) { return nil }
    if let name = tag("command-name", in: trimmed) {
      let args = tag("command-args", in: trimmed) ?? ""
      return ((args.isEmpty ? name : "\(name) \(args)"), true)
    }
    if trimmed.hasPrefix("[Request interrupted") { return ("Interrupted", true) }
    return (trimmed, false)
  }

  private static func tag(_ name: String, in text: String) -> String? {
    guard let open = text.range(of: "<\(name)>"),
      let close = text.range(of: "</\(name)>", range: open.upperBound..<text.endIndex)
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
    /// The option's description: the lines indented under it on screen, or
    /// the exact text from the transcript (see `withDetails(from:)`).
    public var detail: String?
    /// A multi-select option's checkbox (`[ ]` / `[✔]`); nil on a single-choice prompt.
    public var isChecked: Bool?
    public var id: Int { number }

    public init(number: Int, label: String, detail: String? = nil, isChecked: Bool? = nil) {
      self.number = number
      self.label = label
      self.detail = detail
      self.isChecked = isChecked
    }

    /// Picking it opens a text field ("Type something", "Tell Claude what to
    /// change") rather than answering.
    public var isFreeText: Bool {
      let lower = label.lowercased()
      return lower.hasPrefix("type something") || lower.hasPrefix("type here") || lower.contains("tell claude what to")
    }
  }

  public var mode: ClaudeMode?
  public var isBusy: Bool
  /// Claude Code's live status line while it works ("Thinking… · 29s · ↓ 2.5k
  /// tokens"): the spinner text above the prompt box, which the transcript
  /// never records.
  public var activity: String?
  /// A numbered prompt waiting on the user (a question or a permission request).
  public var prompt: String?
  public var choices: [Choice]
  /// The prompt is `ExitPlanMode`'s "Would you like to proceed?".
  public var isPlanApproval: Bool
  /// The cursor is in a question's "Type something" field: Claude Code's
  /// footer reads "enter to submit", and digits are typed as text there.
  public var isTypingFreeText: Bool

  /// Options are checkboxes: a digit toggles one, and Submit (→) moves on to
  /// Claude's "Review your answers" page.
  public var isMultiSelect: Bool { choices.contains { $0.isChecked != nil } }

  public init(
    mode: ClaudeMode? = nil,
    isBusy: Bool = false,
    activity: String? = nil,
    prompt: String? = nil,
    choices: [Choice] = [],
    isPlanApproval: Bool = false,
    isTypingFreeText: Bool = false
  ) {
    self.mode = mode
    self.isBusy = isBusy
    self.activity = activity
    self.prompt = prompt
    self.choices = choices
    self.isPlanApproval = isPlanApproval
    self.isTypingFreeText = isTypingFreeText
  }

  /// Spinner glyphs Claude Code cycles through in front of its status line.
  static let spinnerGlyphs: Set<Character> = ["·", "✢", "✳", "✶", "✻", "✽", "*"]

  /// "✻ Lollygagging… (29s · ↓ 2.5k tokens · esc to interrupt)" →
  /// "Lollygagging… · 29s · ↓ 2.5k tokens".
  static func parseActivity(_ line: String) -> String? {
    guard let glyph = line.first, spinnerGlyphs.contains(glyph) else { return nil }
    let rest = line.dropFirst().trimmingCharacters(in: .whitespaces)
    guard let open = rest.firstIndex(of: "("), rest.hasSuffix(")") else { return nil }
    let verb = rest[..<open].trimmingCharacters(in: .whitespaces)
    guard verb.hasSuffix("…"), !verb.isEmpty else { return nil }
    let parts = rest[rest.index(after: open)..<rest.index(before: rest.endIndex)]
      .split(separator: "·")
      .map { $0.trimmingCharacters(in: .whitespaces) }
      .filter { !$0.isEmpty && !$0.lowercased().contains("esc to interrupt") }
    return ([verb] + parts).joined(separator: " · ")
  }

  /// Footer hints of Claude Code's choice prompts. The plan-approval prompt
  /// shows only its editor hint ("ctrl+g to edit in Nvim · <plan path>").
  static let choosingHints = [
    "esc to cancel", "enter to select", "enter to confirm", "ctrl+g to edit", "ctrl-g to edit",
  ]

  public init(lines: [String]) {
    // The CLI sends the last 60 lines; a question with described options
    // easily runs past 30.
    let raw = Array(lines.suffix(60))
    let tail = raw.map { $0.trimmingCharacters(in: .whitespaces) }
    let footer = tail.suffix(4).joined(separator: " ").lowercased()
    mode = ClaudeMode.allCases.first { footer.contains($0.footer) }
    isBusy = tail.suffix(8).contains { $0.lowercased().contains("esc to interrupt") }
    activity = isBusy ? tail.suffix(12).reversed().lazy.compactMap(Self.parseActivity).first : nil
    prompt = nil
    choices = []
    isPlanApproval = false
    let hints = tail.suffix(8).map { $0.lowercased() }
    isTypingFreeText =
      hints.contains { $0.contains("enter to submit") } && !hints.contains { $0.contains("enter to select") }
    // The review page ("Submit answers / Cancel") has no footer hint. Its
    // heading sits above one summary per question, so with several questions
    // it's far from the bottom: look for it anywhere, but only when the page
    // ends in its own Submit answers choice.
    let isReview =
      tail.suffix(8).contains { $0.lowercased().contains(Self.reviewSubmit) }
      && tail.contains { $0.lowercased() == Self.reviewHeading }
    guard isReview || hints.contains(where: { line in Self.choosingHints.contains { line.contains($0) } }) else {
      return
    }
    var firstChoiceIndex: Int?
    // Column of the current choice's number; deeper-indented lines under it
    // are its description.
    var column: Int?
    var details: [String] = []
    func flushDetail() {
      guard !choices.isEmpty, !details.isEmpty else { return }
      choices[choices.count - 1].detail = details.joined(separator: " ")
    }
    for (index, line) in raw.enumerated() {
      if let (choice, numberColumn) = Self.parseChoice(line) {
        flushDetail()
        details = []
        if choices.last.map({ choice.number <= $0.number }) == true {
          // A new list started further down; keep only the last one.
          choices = []
          firstChoiceIndex = nil
        }
        if firstChoiceIndex == nil { firstChoiceIndex = index }
        choices.append(choice)
        column = numberColumn
        continue
      }
      guard let numberColumn = column else { continue }
      let text = tail[index]
      if text.isEmpty { continue }
      let indent = line.prefix { $0 == " " }.count
      if indent > numberColumn {
        details.append(text)
      } else {
        column = nil
      }
    }
    flushDetail()
    if isReview, !choices.isEmpty {
      prompt = "Review your answers"
    } else if let first = firstChoiceIndex {
      prompt = Self.prompt(above: first, in: tail)
    }
    isPlanApproval =
      !choices.isEmpty
      && (prompt?.lowercased().contains("would you like to proceed") == true
        || hints.contains { $0.contains("ctrl+g to edit") || $0.contains("ctrl-g to edit") })
  }

  /// Fills each choice's description from the pending `AskUserQuestion`
  /// call: exact text, where the screen may have wrapped or cut it.
  public func withDetails(from questions: [ClaudeQuestion]) -> ClaudeScreen {
    guard !choices.isEmpty, !questions.isEmpty else { return self }
    let current = prompt.flatMap { prompt in questions.first { $0.question == prompt } }
    let ordered = (current.map { [$0] } ?? []) + questions
    var copy = self
    for index in copy.choices.indices {
      let label = Self.normalized(copy.choices[index].label)
      let match = ordered.lazy.flatMap(\.options).first { option in
        let candidate = Self.normalized(option.label)
        if label.hasSuffix("…") { return candidate.hasPrefix(label.dropLast()) }
        return candidate == label
      }
      if let description = match?.description { copy.choices[index].detail = description }
    }
    return copy
  }

  static let reviewHeading = "review your answers"
  static let reviewSubmit = "submit answers"

  /// The question above the first choice. A long one wraps over several
  /// lines; skip blank lines just above the list, then take lines up to the
  /// next blank line, rule, or question tab bar (`←  ☐ Fruits  ✔ Submit  →`).
  /// A left bar (`│ `) on the question's lines is dropped.
  static func prompt(above first: Int, in tail: [String]) -> String? {
    var lines: [String] = []
    for raw in tail[..<first].reversed() {
      // A long question is drawn with a bar down its left edge (`│ `).
      let line = raw.hasPrefix("│") ? raw.dropFirst().trimmingCharacters(in: .whitespaces) : raw
      let isRule = !line.isEmpty && line.allSatisfy { "─━-═".contains($0) }
      let isTabBar = line.hasPrefix("←") || line.hasPrefix("☐") || line.hasPrefix("☒") || line.hasPrefix("✔")
      if line.isEmpty {
        if lines.isEmpty { continue }
        break
      }
      if isRule || isTabBar || choice(line) != nil || lines.count == 4 { break }
      lines.insert(line, at: 0)
    }
    return lines.isEmpty ? nil : lines.joined(separator: " ")
  }

  /// Drops a multi-select checkbox (`[ ] `, `[✔] `) from a label.
  private static func normalized(_ label: String) -> String {
    var text = Substring(label.trimmingCharacters(in: .whitespaces))
    if text.hasPrefix("["), let close = text.firstIndex(of: "]"), text.distance(from: text.startIndex, to: close) <= 2 {
      text = text[text.index(after: close)...].drop { $0 == " " }
    }
    return String(text)
  }

  /// `❯ 1. Yes` or `  2. No`; descriptions on following lines are read by `init(lines:)`.
  static func choice(_ line: String) -> Choice? { parseChoice(line)?.choice }

  /// The choice and the column its number starts at.
  static func parseChoice(_ line: String) -> (choice: Choice, column: Int)? {
    var text = Substring(line)
    var column = 0
    while let first = text.first, first == " " || first == "❯" {
      text = text.dropFirst()
      column += 1
    }
    guard let dot = text.firstIndex(of: "."), let number = Int(text[..<dot]), (1...9).contains(number) else {
      return nil
    }
    var label = text[text.index(after: dot)...].trimmingCharacters(in: .whitespaces)
    var isChecked: Bool?
    if label.hasPrefix("["), let close = label.firstIndex(of: "]"), label.distance(from: label.startIndex, to: close) <= 2 {
      let mark = label[label.index(after: label.startIndex)..<close]
      isChecked = !mark.trimmingCharacters(in: .whitespaces).isEmpty
      label = label[label.index(after: close)...].trimmingCharacters(in: .whitespaces)
    }
    guard !label.isEmpty else { return nil }
    return (Choice(number: number, label: label, isChecked: isChecked), column)
  }
}
