import Foundation

/// Fork (actionable pushes): the prompt an agent is parked on, carried in an
/// awaiting-input push so the phone (and a paired watch, which mirrors the
/// phone's notification actions) can show it and answer it.
///
/// The Mac builds it from the tab's screen (`ClaudeScreen`), the same reader
/// the chat uses. The phone never trusts it for typing: before it presses a
/// key it reads the live screen again and compares `promptID`.
public struct RemotePushPrompt: Codable, Equatable, Sendable {
  public enum Kind: String, Codable, Sendable {
    case question
    case plan
    case permission
  }

  public struct Choice: Codable, Equatable, Sendable {
    public var number: Int
    public var label: String
    /// The option's description (issue #74 phase 2). Absent from an older Mac.
    public var description: String?
    /// A multi-select option's checkbox; nil on a single-choice prompt.
    public var isChecked: Bool?

    public init(number: Int, label: String, description: String? = nil, isChecked: Bool? = nil) {
      self.number = number
      self.label = label
      self.description = description
      self.isChecked = isChecked
    }
  }

  /// How much text to keep. A push is at most 4 KB and its alert repeats the
  /// question and the labels; the phone's relay to the watch has room for more.
  public enum Detail: Sendable {
    case push
    case relay

    public var maxPlanBytes: Int { self == .push ? 400 : 6000 }
    var maxDescriptionBytes: Int { self == .push ? 80 : 400 }
  }

  public var kind: Kind
  /// Hash of the surface, the question and every choice on screen.
  public var promptID: String
  public var question: String?
  /// The choices that answer outright (no free-text field), as numbered on screen.
  public var choices: [Choice]
  public var isMultiSelect: Bool
  /// The opening of the plan, on a plan approval.
  public var planSummary: String?

  public init(
    kind: Kind,
    promptID: String,
    question: String?,
    choices: [Choice],
    isMultiSelect: Bool = false,
    planSummary: String? = nil
  ) {
    self.kind = kind
    self.promptID = promptID
    self.question = question
    self.choices = choices
    self.isMultiSelect = isMultiSelect
    self.planSummary = planSummary
  }

  // A push is at most 4 KB, and the alert repeats this text: clip by bytes.
  static let maxQuestionBytes = 300
  static let maxLabelBytes = 48
  static let maxChoices = 9

  /// Nil when the screen shows no numbered prompt.
  public init?(surfaceID: String, screen: ClaudeScreen, plan: String?, detail: Detail = .push) {
    guard let promptID = Self.promptID(surfaceID: surfaceID, screen: screen) else { return nil }
    self.promptID = promptID
    if screen.isPlanApproval {
      kind = .plan
    } else if Self.isPermission(screen) {
      kind = .permission
    } else {
      kind = .question
    }
    question = screen.prompt.map { Self.clipped($0, maxBytes: Self.maxQuestionBytes) }
    choices = Self.answers(in: screen).prefix(Self.maxChoices).map {
      Choice(
        number: $0.number,
        label: Self.clipped($0.label, maxBytes: Self.maxLabelBytes),
        description: $0.detail.map { Self.clipped($0, maxBytes: detail.maxDescriptionBytes) },
        isChecked: $0.isChecked
      )
    }
    isMultiSelect = screen.isMultiSelect
    planSummary =
      screen.isPlanApproval ? plan.flatMap { Self.summary(ofPlan: $0, maxBytes: detail.maxPlanBytes) } : nil
  }
}

// MARK: - Identity.

extension RemotePushPrompt {
  /// The same on the Mac and the phone: 64-bit FNV-1a over the fields, so it
  /// needs no library and never changes between launches (unlike `Hasher`).
  public static func promptID(surfaceID: String, question: String?, choices: [String]) -> String {
    var hash: UInt64 = 0xcbf2_9ce4_8422_2325
    for field in [surfaceID.lowercased(), question ?? ""] + choices {
      for byte in field.utf8 {
        hash ^= UInt64(byte)
        hash = hash &* 0x0000_0100_0000_01b3
      }
      // Field separator, so ["ab", "c"] and ["a", "bc"] differ.
      hash ^= 0xff
      hash = hash &* 0x0000_0100_0000_01b3
    }
    let hex = String(hash, radix: 16)
    return String(repeating: "0", count: 16 - hex.count) + hex
  }

  /// Nil when the screen shows no numbered prompt. Checkbox marks are left
  /// out, so ticking a multi-select option keeps the prompt's identity.
  public static func promptID(surfaceID: String, screen: ClaudeScreen) -> String? {
    guard !screen.choices.isEmpty else { return nil }
    return promptID(
      surfaceID: surfaceID,
      question: screen.prompt,
      choices: screen.choices.map { "\($0.number). \($0.label)" }
    )
  }
}

// MARK: - Reading the screen.

extension RemotePushPrompt {
  /// The choices that answer outright: everything above the first free-text
  /// field ("Type something", "Tell Claude what to change") and, on a plan
  /// approval, above "No, keep planning".
  public static func answers(in screen: ClaudeScreen) -> [ClaudeScreen.Choice] {
    let end =
      screen.choices.firstIndex { $0.isFreeText || (screen.isPlanApproval && isRejection($0)) }
      ?? screen.choices.endIndex
    return Array(screen.choices[..<end])
  }

  /// The choice typed text goes to: a free-text field, or the plan's
  /// "No, keep planning" (Claude then takes the text as the next prompt).
  public static func textChoice(in screen: ClaudeScreen) -> ClaudeScreen.Choice? {
    screen.choices.first(where: \.isFreeText)
      ?? (screen.isPlanApproval ? screen.choices.first(where: isRejection) : nil)
  }

  /// Claude Code's permission prompts lead with "Yes" and offer a "No".
  public static func isPermission(_ screen: ClaudeScreen) -> Bool {
    guard !screen.isPlanApproval, !screen.isMultiSelect, screen.choices.count >= 2,
      let first = screen.choices.first
    else { return false }
    return first.label.lowercased().hasPrefix("yes") && screen.choices.contains(where: isRejection)
  }

  static func isRejection(_ choice: ClaudeScreen.Choice) -> Bool {
    let label = choice.label.lowercased()
    return label == "no" || label.hasPrefix("no,") || label.hasPrefix("no ")
  }

  /// The plan's first lines, without heading marks or blank lines.
  static func summary(ofPlan plan: String, maxBytes: Int) -> String? {
    let lines = plan.split(whereSeparator: \.isNewline)
      .map { line in line.drop { $0 == "#" }.trimmingCharacters(in: .whitespaces) }
      .filter { !$0.isEmpty }
    guard !lines.isEmpty else { return nil }
    return clipped(lines.joined(separator: "\n"), maxBytes: maxBytes)
  }

  static func clipped(_ text: String, maxBytes: Int) -> String {
    guard text.utf8.count > maxBytes else { return text }
    var kept = ""
    var bytes = 0
    for character in text {
      bytes += String(character).utf8.count
      if bytes > maxBytes { break }
      kept.append(character)
    }
    return kept.trimmingCharacters(in: .whitespacesAndNewlines) + "…"
  }
}

// MARK: - Alert text.

extension RemotePushPrompt {
  /// "1) Foo · 2) Bar"
  public var numberedChoices: String {
    choices.map { "\($0.number)) \($0.label)" }.joined(separator: " · ")
  }

  /// The question plus its numbered options, or the start of the plan.
  public var alertBody: String {
    switch kind {
    case .plan:
      let opening = planSummary ?? question ?? "A plan is ready for review."
      // One way to approve needs no list; several are told apart by number.
      return choices.count > 1 ? opening + "\n" + numberedChoices : opening
    case .question, .permission:
      return [question, choices.isEmpty ? nil : numberedChoices].compactMap { $0 }.joined(separator: "\n")
    }
  }
}

// MARK: - Categories.

/// The fixed notification categories the companion registers at launch, and
/// the one a prompt's push asks for (`aps.category`). Categories can't be
/// built per push, so each shape of prompt has its own.
public enum RemotePushCategory {
  public struct Action: Equatable, Sendable {
    public var identifier: String
    public var title: String
    public var isTextInput: Bool
    public var isDestructive: Bool

    public init(identifier: String, title: String, isTextInput: Bool = false, isDestructive: Bool = false) {
      self.identifier = identifier
      self.title = title
      self.isTextInput = isTextInput
      self.isDestructive = isDestructive
    }
  }

  public struct Category: Equatable, Sendable {
    public var identifier: String
    public var actions: [Action]
  }

  public static let planApproval = "PLAN_APPROVAL"
  public static let permission = "PERMISSION"
  /// Buttons a notification can sensibly carry.
  public static let maxChoiceActions = 4

  public static func choice(_ count: Int) -> String { "CHOICE_\(count)" }

  /// `PLAN_APPROVAL` for a plan with one way to approve, `PLAN_APPROVAL_2`…
  /// for one that offers several (auto-accept edits, approve each edit, …).
  public static func planIdentifier(approvals count: Int) -> String {
    count == 1 ? planApproval : "\(planApproval)_\(count)"
  }

  /// Nil means no buttons: the push only opens the chat. That covers
  /// multi-select questions, more than four choices, and prompts with nothing
  /// to pick from (an `auth` block has no numbered prompt at all).
  public static func identifier(for prompt: RemotePushPrompt) -> String? {
    guard !prompt.isMultiSelect else { return nil }
    let count = prompt.choices.count
    switch prompt.kind {
    case .plan:
      return (1...maxChoiceActions).contains(count) ? planIdentifier(approvals: count) : nil
    case .permission:
      return count >= 1 ? permission : nil
    case .question:
      return (2...maxChoiceActions).contains(count) ? choice(count) : nil
    }
  }

  public static var all: [Category] {
    let other = Action(identifier: RemotePromptAction.textIdentifier, title: "Other…", isTextInput: true)
    let reject = Action(
      identifier: RemotePromptAction.textIdentifier, title: "Reject with feedback", isTextInput: true)
    let plans = (1...maxChoiceActions).map { count in
      Category(
        identifier: planIdentifier(approvals: count),
        actions: (1...count).map {
          Action(
            identifier: RemotePromptAction.choiceIdentifier($0), title: count == 1 ? "Approve" : "Approve \($0)")
        } + [reject]
      )
    }
    let choices = (2...maxChoiceActions).map { count in
      Category(
        identifier: choice(count),
        actions: (1...count).map {
          Action(identifier: RemotePromptAction.choiceIdentifier($0), title: String($0))
        } + [other]
      )
    }
    let allowDeny = Category(
      identifier: permission,
      actions: [
        Action(identifier: RemotePromptAction.allowIdentifier, title: "Allow"),
        Action(identifier: RemotePromptAction.denyIdentifier, title: "Deny", isDestructive: true),
      ]
    )
    return plans + choices + [allowDeny]
  }
}

// MARK: - Actions.

/// What a notification button asks for, and the keys that do it.
public enum RemotePromptAction: Codable, Equatable, Sendable {
  /// The nth answer (`RemotePushPrompt.answers(in:)`), counted from 1.
  case choice(Int)
  /// "Other…" or "Reject with feedback".
  case text(String)
  case allow
  case deny
  /// Issue #74 phase 2 (watch): the numbers, as on screen, of the boxes a
  /// multi-select question should have ticked when it moves on.
  case multiSelect([Int])

  public static let textIdentifier = "PROMPT_TEXT"
  public static let allowIdentifier = "PROMPT_ALLOW"
  public static let denyIdentifier = "PROMPT_DENY"
  static let choicePrefix = "PROMPT_CHOICE_"

  public static func choiceIdentifier(_ position: Int) -> String { "\(choicePrefix)\(position)" }

  /// Nil for anything that isn't one of our buttons (a plain tap, a dismissal).
  public init?(identifier: String, text: String?) {
    switch identifier {
    case Self.allowIdentifier:
      self = .allow
    case Self.denyIdentifier:
      self = .deny
    case Self.textIdentifier:
      self = .text(text ?? "")
    default:
      guard identifier.hasPrefix(Self.choicePrefix), let position = Int(identifier.dropFirst(Self.choicePrefix.count))
      else { return nil }
      self = .choice(position)
    }
  }

  public enum Step: Equatable, Sendable {
    case key(RemoteCommandBuilder.Key)
    case text(String)
  }

  /// The keys to press on `screen`, the live one. Nil when the screen has no
  /// place for this action: press nothing.
  public func steps(on screen: ClaudeScreen, kind: RemotePushPrompt.Kind) -> [Step]? {
    switch self {
    case .choice(let position):
      let answers = RemotePushPrompt.answers(in: screen)
      guard !screen.isMultiSelect, answers.indices.contains(position - 1),
        let key = RemoteCommandBuilder.Key.digit(answers[position - 1].number)
      else { return nil }
      return [.key(key)]
    case .text(let text):
      let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
      guard !trimmed.isEmpty, !screen.isMultiSelect,
        let number = RemotePushPrompt.textChoice(in: screen)?.number,
        let key = RemoteCommandBuilder.Key.digit(number)
      else { return nil }
      return [.key(key), .text(trimmed)]
    case .allow:
      guard kind == .permission, RemotePushPrompt.isPermission(screen),
        let number = screen.choices.first?.number,
        let key = RemoteCommandBuilder.Key.digit(number)
      else { return nil }
      return [.key(key)]
    case .deny:
      guard kind == .permission, RemotePushPrompt.isPermission(screen) else { return nil }
      return [.key(.esc)]
    case .multiSelect(let numbers):
      let boxes = screen.choices.filter { $0.isChecked != nil }
      let wanted = Set(numbers)
      guard screen.isMultiSelect, wanted.isSubset(of: boxes.map(\.number)) else { return nil }
      var steps: [Step] = []
      for box in boxes where box.isChecked != wanted.contains(box.number) {
        guard let key = RemoteCommandBuilder.Key.digit(box.number) else { return nil }
        steps.append(.key(key))
      }
      // → moves on: to the next question, or to "Review your answers", which
      // is a prompt of its own with its own `promptID`.
      return steps + [.key(.right)]
    }
  }
}
