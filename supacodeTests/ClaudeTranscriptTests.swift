import Foundation
import SupacodeRemoteKit
import Testing

// Transcript fixtures are one JSON object per line, so they run long.
// swiftlint:disable line_length

/// Fork (remote companion): the native Claude view's transcript and screen parsing.
struct ClaudeTranscriptTests {
  /// Synthetic lines in the shape `supacode remote claude` emits.
  static let jsonl = """
    {"type":"permission-mode","permissionMode":"bypassPermissions"}
    {"type":"ai-title","aiTitle":"Fix the build"}
    {"type":"user","uuid":"u1","message":{"role":"user","content":"Fix the build"}}
    {"type":"assistant","uuid":"a1","message":{"id":"m1","role":"assistant","model":"claude-opus-5-5","content":[{"type":"text","text":"Looking."}]}}
    {"type":"assistant","uuid":"a2","message":{"id":"m1","role":"assistant","model":"claude-opus-5-5","content":[{"type":"tool_use","id":"t1","name":"Bash","input":{"command":"make build","description":"Build the app"}}]}}
    {"type":"user","uuid":"u2","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"t1","content":"error: missing file","is_error":true}]}}
    {"type":"assistant","uuid":"a3","message":{"id":"m2","role":"assistant","model":"claude-opus-5-5","content":[{"type":"text","text":"First part."}]}}
    {"type":"assistant","uuid":"a4","message":{"id":"m2","role":"assistant","model":"claude-opus-5-5","content":[{"type":"text","text":"Second part."}]}}
    {"type":"user","uuid":"u3","message":{"role":"user","content":"<command-name>/model</command-name>\\n<command-args>sonnet</command-args>"}}
    {"type":"system","subtype":"compact_boundary","uuid":"s1"}
    """

  static func lines(_ text: String) throws -> [ClaudeTranscriptLine] {
    try text.split(separator: "\n").map { try JSONDecoder().decode(ClaudeTranscriptLine.self, from: Data($0.utf8)) }
  }

  @Test func buildsChatItemsAndMetadata() throws {
    var transcript = ClaudeTranscript()
    transcript.append(try Self.lines(Self.jsonl))
    #expect(transcript.title == "Fix the build")
    #expect(transcript.permissionMode == "bypassPermissions")
    #expect(transcript.model == "claude-opus-5-5")
    #expect(
      transcript.items == [
        .user(id: "u1", text: "Fix the build"),
        .assistant(id: "a1", text: "Looking."),
        .tool(
          ClaudeToolCall(
            id: "t1", name: "Bash", summary: "Build the app", status: .failed, result: "error: missing file")),
        .assistant(id: "a3", text: "First part.\n\nSecond part."),
        .note(id: "u3", text: "/model sonnet"),
        .compacted(id: "s1"),
      ])
    #expect(transcript.lastUserText == "Fix the build")
  }

  @Test func anEditShowsItsInputDiffThenTheResultPatch() throws {
    let all = try Self.lines(
      """
      {"type":"assistant","uuid":"a1","message":{"id":"m1","role":"assistant","content":[{"type":"tool_use","id":"t1","name":"Edit","input":{"file_path":"/tmp/app/main.swift","old_string":"let a = 1\\nlet b = 2","new_string":"let a = 3"}}]}}
      {"type":"user","uuid":"u1","toolUseResult":{"structuredPatch":[{"oldStart":10,"newStart":10,"lines":[" import Foundation","-let a = 1","-let b = 2","+let a = 3","\\\\ No newline at end of file"]}],"truncated":true},"message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"t1","content":"Updated"}]}}
      """)
    var transcript = ClaudeTranscript()
    transcript.append(Array(all.prefix(1)))
    guard case .tool(let running) = transcript.items.last else {
      Issue.record("expected a tool row")
      return
    }
    #expect(running.summary == "main.swift")
    #expect(running.diff == [ClaudeDiffHunk(lines: ["-let a = 1", "-let b = 2", "+let a = 3"])])
    #expect(running.diff[0].rows.map(\.number) == [nil, nil, nil])
    #expect(!running.isDiffTruncated)

    transcript.append(Array(all.dropFirst()))
    guard case .tool(let finished) = transcript.items.last else {
      Issue.record("expected a tool row")
      return
    }
    #expect(finished.status == .succeeded)
    #expect(finished.isDiffTruncated)
    #expect(
      finished.diff[0].rows == [
        .init(kind: .context, number: 10, text: "import Foundation"),
        .init(kind: .removed, number: 11, text: "let a = 1"),
        .init(kind: .removed, number: 12, text: "let b = 2"),
        .init(kind: .added, number: 11, text: "let a = 3"),
      ])
    #expect(finished.diffStat.added == 1)
    #expect(finished.diffStat.removed == 2)
  }

  @Test func aWriteShowsItsContentAsAddedLinesAndAResultWithoutAPatchKeepsThem() throws {
    var transcript = ClaudeTranscript()
    transcript.append(
      try Self.lines(
        """
        {"type":"assistant","uuid":"a1","message":{"id":"m1","role":"assistant","content":[{"type":"tool_use","id":"t1","name":"Write","input":{"file_path":"/tmp/a.txt","content":"one\\ntwo\\n"}}]}}
        {"type":"user","uuid":"u1","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"t1","content":"Created"}]}}
        """))
    guard case .tool(let call) = transcript.items.last else {
      Issue.record("expected a tool row")
      return
    }
    #expect(call.diff == [ClaudeDiffHunk(lines: ["+one", "+two"])])
  }

  @Test func aTodoWriteCarriesItsList() throws {
    var transcript = ClaudeTranscript()
    transcript.append(
      try Self.lines(
        """
        {"type":"assistant","uuid":"a1","message":{"id":"m1","role":"assistant","content":[{"type":"tool_use","id":"t1","name":"TodoWrite","input":{"todos":[{"content":"Read the code","status":"completed","activeForm":"Reading"},{"content":"Fix it","status":"in_progress","activeForm":"Fixing"},{"content":"Test","status":"pending","activeForm":"Testing"}]}}]}}
        """))
    guard case .tool(let call) = transcript.items.last else {
      Issue.record("expected a tool row")
      return
    }
    #expect(call.summary == "1 of 3 done")
    #expect(
      call.todos == [
        ClaudeTodo(content: "Read the code", status: .completed),
        ClaudeTodo(content: "Fix it", status: .inProgress),
        ClaudeTodo(content: "Test", status: .pending),
      ])
    #expect(call.diff.isEmpty)
  }

  @Test func markdownSplitsIntoBlocks() {
    let text = """
      # Title
      Intro **bold**
      second line

      > quoted
      > more

      - one
        wrapped
        - nested
      - [x] done
      1. first
      2) second

      ---
      | Name | Value |
      |------|:-----:|
      | a \\| b | 1 |
      | c |

      ```swift
      let x = 1
      - not a list
      ```
      after
      """
    #expect(
      ChatMarkdown.blocks(text) == [
        .heading(level: 1, text: "Title"),
        .paragraph("Intro **bold**\nsecond line"),
        .quote("quoted\nmore"),
        .listItem(depth: 0, marker: "•", text: "one wrapped"),
        .listItem(depth: 1, marker: "•", text: "nested"),
        .listItem(depth: 0, marker: "☑", text: "done"),
        .listItem(depth: 0, marker: "1.", text: "first"),
        .listItem(depth: 0, marker: "2.", text: "second"),
        .rule,
        .table(header: ["Name", "Value"], rows: [["a | b", "1"], ["c", ""]]),
        .code("let x = 1\n- not a list", language: "swift"),
        .paragraph("after"),
      ])
  }

  @Test func codeFenceWithoutALanguageHasNone() {
    #expect(ChatMarkdown.blocks("```\nplain\n```") == [.code("plain")])
  }

  @Test func highlightsKeywordsStringsCommentsAndNumbers() {
    #expect(
      ChatCodeHighlighter.tokens("let x = 1.5 // one\nprint(\"hi\")", language: "swift") == [
        ChatCodeToken(kind: .keyword, text: "let"),
        ChatCodeToken(kind: .plain, text: " x = "),
        ChatCodeToken(kind: .number, text: "1.5"),
        ChatCodeToken(kind: .plain, text: " "),
        ChatCodeToken(kind: .comment, text: "// one"),
        ChatCodeToken(kind: .plain, text: "\nprint("),
        ChatCodeToken(kind: .string, text: "\"hi\""),
        ChatCodeToken(kind: .plain, text: ")"),
      ])
    #expect(
      ChatCodeHighlighter.tokens("# note\nx = 'it' if y else None", language: "python") == [
        ChatCodeToken(kind: .comment, text: "# note"),
        ChatCodeToken(kind: .plain, text: "\nx = "),
        ChatCodeToken(kind: .string, text: "'it'"),
        ChatCodeToken(kind: .plain, text: " "),
        ChatCodeToken(kind: .keyword, text: "if"),
        ChatCodeToken(kind: .plain, text: " y "),
        ChatCodeToken(kind: .keyword, text: "else"),
        ChatCodeToken(kind: .plain, text: " "),
        ChatCodeToken(kind: .keyword, text: "None"),
      ])
    #expect(
      ChatCodeHighlighter.tokens("SELECT id /* all */", language: "sql") == [
        ChatCodeToken(kind: .keyword, text: "SELECT"),
        ChatCodeToken(kind: .plain, text: " id "),
        ChatCodeToken(kind: .comment, text: "/* all */"),
      ])
  }

  @Test func highlightingLeavesLookalikesPlain() {
    // No language, an unknown one, a shell's `$#`, a flag, an apostrophe, a member, a variable and a
    // string cut off after a backslash.
    for (code, language) in [
      ("let x = 1", nil), ("let x = 1", "text"), ("echo $# --for", "sh"), ("name: don't", "yaml"),
      ("x.default", "swift"), ("echo $in", "sh"), ("\"a\\", "swift"),
    ] as [(String, String?)] {
      #expect(ChatCodeHighlighter.tokens(code, language: language) == [ChatCodeToken(kind: .plain, text: code)])
    }
    #expect(ChatCodeHighlighter.tokens("", language: "swift").isEmpty)
  }

  @Test func highlightsEachLanguageFamilysOwnKeywords() {
    for (language, (code, keywords)) in [
      "kotlin": ("object A { fun f() { val x = y } }", ["object", "fun", "val"]),
      "rust": ("use std::io;\nmod a;\nloop {}", ["use", "mod", "loop"]),
      "go": ("type T int\nfor i := range xs { go f(i) }", ["type", "for", "range", "go"]),
      "dockerfile": ("FROM node AS build\nRUN npm run build\nCOPY . /app", ["FROM", "AS", "RUN", "COPY"]),
      "swift": ("let type = range", ["let"]),
    ] as [String: (String, [String])] {
      let found = ChatCodeHighlighter.tokens(code, language: language).filter { $0.kind == .keyword }.map(\.text)
      #expect(found == keywords)
    }
  }

  @Test func highlightsStringsAndCommentsAcrossLines() {
    #expect(
      ChatCodeHighlighter.tokens("x = \"\"\"a\n'b' # c\n\"\"\"\ny", language: "python") == [
        ChatCodeToken(kind: .plain, text: "x = "),
        ChatCodeToken(kind: .string, text: "\"\"\"a\n'b' # c\n\"\"\""),
        ChatCodeToken(kind: .plain, text: "\ny"),
      ])
    #expect(
      ChatCodeHighlighter.tokens("\"\"\"abc", language: "python") == [
        ChatCodeToken(kind: .string, text: "\"\"\"abc")
      ])
    #expect(
      ChatCodeHighlighter.tokens("const s = `a\nb`;", language: "js") == [
        ChatCodeToken(kind: .keyword, text: "const"),
        ChatCodeToken(kind: .plain, text: " s = "),
        ChatCodeToken(kind: .string, text: "`a\nb`"),
        ChatCodeToken(kind: .plain, text: ";"),
      ])
    #expect(
      ChatCodeHighlighter.tokens("\"a\\\"b\" c", language: "swift") == [
        ChatCodeToken(kind: .string, text: "\"a\\\"b\""),
        ChatCodeToken(kind: .plain, text: " c"),
      ])
    #expect(
      ChatCodeHighlighter.tokens("x /* open\nmore", language: "swift") == [
        ChatCodeToken(kind: .plain, text: "x "),
        ChatCodeToken(kind: .comment, text: "/* open\nmore"),
      ])
  }

  @Test func markdownLeavesLookalikesAsProse() {
    #expect(ChatMarkdown.blocks("**Note** this | that\n#hashtag") == [.paragraph("**Note** this | that\n#hashtag")])
  }

  @Test func hidesHarnessInjectedTurns() throws {
    var transcript = ClaudeTranscript()
    transcript.append(
      try Self.lines(
        """
        {"type":"user","uuid":"u1","message":{"role":"user","content":"Ship it"}}
        {"type":"user","uuid":"u2","message":{"role":"user","content":"<task-notification>\\n<status>completed</status>\\n</task-notification>"}}
        {"type":"user","uuid":"u3","message":{"role":"user","content":[{"type":"text","text":"<system-reminder>note</system-reminder>"}]}}
        """))
    #expect(transcript.items == [.user(id: "u1", text: "Ship it")])
    #expect(transcript.lastUserText == "Ship it")
  }

  @Test func showsAPhotoNoteInsteadOfImageTags() throws {
    var transcript = ClaudeTranscript()
    transcript.append(
      try Self.lines(
        """
        {"type":"user","uuid":"u1","message":{"role":"user","content":[{"type":"text","text":"Look at this\\n\\n[Image #1] Attached files:"},{"type":"image","source":{"type":"base64","data":"AA=="}}]}}
        {"type":"user","uuid":"u2","message":{"role":"user","content":"[Image #2] [Image #3] Attached files:"}}
        """))
    #expect(
      transcript.items == [
        .user(id: "u1", text: "Look at this"),
        .note(id: "u1-photos", text: "📷 1 photo"),
        .note(id: "u2-photos", text: "📷 2 photos"),
      ])
    #expect(transcript.lastUserText == "Look at this")
  }

  @Test func appendsIncrementallyAndPairsLateToolResults() throws {
    let all = try Self.lines(Self.jsonl)
    var transcript = ClaudeTranscript()
    transcript.append(Array(all.prefix(5)))
    guard case .tool(let running) = transcript.items.last else {
      Issue.record("expected a tool row")
      return
    }
    #expect(running.status == .running)
    transcript.append(Array(all.dropFirst(5)))
    guard case .tool(let finished) = transcript.items[2] else {
      Issue.record("expected the tool row to stay in place")
      return
    }
    #expect(finished.status == .failed)
  }

  @Test func readsModeBusyAndChoicesFromTheScreen() {
    let screen = ClaudeScreen(lines: [
      "⏺ Answered earlier:",
      "  1. Not a prompt, just output",
      "────────",
      " ☐ Color",
      "Which color do you prefer?",
      "❯ 1. Red",
      "     Pro: bold",
      "  2. Blue",
      "  3. Type something.",
      "Enter to select · ↑/↓ to navigate · Esc to cancel",
      "  ⏸ manual mode on · ? for shortcuts",
    ])
    #expect(screen.mode == .manual)
    #expect(!screen.isBusy)
    #expect(screen.choices.map(\.label) == ["Red", "Blue", "Type something."])
    #expect(screen.prompt == "Which color do you prefer?")

    let busy = ClaudeScreen(lines: [
      "✻ Working… (12s · esc to interrupt)", "  ⏵⏵ bypass permissions on (shift+tab to cycle)",
    ])
    #expect(busy.mode == .bypass)
    #expect(busy.isBusy)
    #expect(busy.choices.isEmpty)
  }

  /// Captured from a live Claude Code session: the plan dialog's footer is
  /// the editor hint, with none of the select/cancel hints.
  static let planApprovalScreen = [
    " 1. [ ] Capture a real plan-approval screen and turn it into a test fixture.",
    " 2. [ ] Work in a fresh worktree off fork/remote-companion.",
    " 3. [ ] ClaudeScreen parser (SupacodeRemoteKit/ClaudeTranscript.swift):",
    "    - Also treat the plan dialog as choosing.",
    "",
    "────────────────────────────────────────",
    " Claude has written up a plan and is ready to execute. Would you like to proceed?",
    "",
    " ❯ 1. Yes, and switch to BYPASS PERMISSIONS (no further prompts) for this session",
    "   2. Yes, manually approve edits",
    "   3. Tell Claude what to change",
    "      shift+tab to approve with this feedback",
    " ↑ 1 more line",
    " ctrl+g to edit in Nvim · ~/.claude/plans/some-plan.md",
  ]

  @Test func readsThePlanApprovalPrompt() {
    let screen = ClaudeScreen(lines: Self.planApprovalScreen)
    #expect(screen.isPlanApproval)
    #expect(screen.prompt == "Claude has written up a plan and is ready to execute. Would you like to proceed?")
    #expect(
      screen.choices.map(\.label) == [
        "Yes, and switch to BYPASS PERMISSIONS (no further prompts) for this session",
        "Yes, manually approve edits",
        "Tell Claude what to change",
      ])
    #expect(screen.choices.map(\.isFreeText) == [false, false, true])
    #expect(screen.choices[2].detail == "shift+tab to approve with this feedback")
    #expect(screen.choices[0].detail == nil)
  }

  @Test func readsOptionDescriptionsAndKeepsLongQuestionsWhole() {
    var lines = (0..<20).map { "output line \($0)" }
    lines += [
      "────────",
      " ☐ Approach",
      "Which approach should the fix take?",
      "",
      "❯ 1. Patch the parser (Recommended)",
      "     Pro: smallest change; Con: still screen-scraped,",
      "     wraps on narrow terminals",
      "  2. Read the transcript",
      "     Pro: exact text; Con: lags the screen",
      "  3. Both",
      "     Pro: robust; Con: more code",
      "  4. Neither",
      "     Pro: no work; Con: bug stays",
      "  5. Type something.",
      "",
      "Enter to select · ↑/↓ to navigate · Esc to cancel",
    ]
    let screen = ClaudeScreen(lines: lines)
    #expect(!screen.isPlanApproval)
    #expect(screen.prompt == "Which approach should the fix take?")
    #expect(screen.choices.count == 5)
    #expect(screen.choices[0].detail == "Pro: smallest change; Con: still screen-scraped, wraps on narrow terminals")
    #expect(screen.choices[3].detail == "Pro: no work; Con: bug stays")
    #expect(screen.choices[4].detail == nil)
    #expect(screen.choices[4].isFreeText)
  }

  @Test func pendingQuestionsFillChoiceDetailsFromTheTranscript() throws {
    let jsonl = """
      {"type":"assistant","uuid":"a1","message":{"id":"m1","role":"assistant","content":[{"type":"tool_use","id":"q1","name":"AskUserQuestion","input":{"questions":[{"question":"Which color?","header":"Color","multiSelect":false,"options":[{"label":"Red","description":"Pro: bold; Con: loud"},{"label":"Blue (Recommended)","description":"Pro: calm; Con: common"}]}]}}]}}
      """
    var transcript = ClaudeTranscript()
    transcript.append(try Self.lines(jsonl))
    #expect(transcript.pendingQuestions.first?.options.map(\.label) == ["Red", "Blue (Recommended)"])

    let screen = ClaudeScreen(lines: [
      "Which color?",
      "❯ 1. Red",
      "     Pro: bold; Con:",
      "  2. Blue (Recommen…",
      "  3. Type something.",
      "Enter to select · Esc to cancel",
    ]).withDetails(from: transcript.pendingQuestions)
    #expect(screen.choices.map(\.detail) == ["Pro: bold; Con: loud", "Pro: calm; Con: common", nil])

    let answered = """
      {"type":"user","uuid":"u1","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"q1","content":"Red"}]}}
      """
    transcript.append(try Self.lines(answered))
    #expect(transcript.pendingQuestions.isEmpty)
  }

  @Test func readsAMultiSelectQuestionAndItsReviewPage() {
    let question = ClaudeScreen(lines: [
      "────────",
      "←  ☒ Fruits  ✔ Submit  →",
      "Which fruits do you want?",
      "❯ 1. [✔] Apple",
      "         Pro: crisp; Con: mealy",
      "  2. [ ] Banana",
      "  3. [✔] Cherry",
      "  4. [ ] Type something",
      "     Submit",
      "────────",
      "  5. Chat about this",
      "Enter to select · ↑/↓ to navigate · Esc to cancel",
    ])
    #expect(question.isMultiSelect)
    #expect(question.prompt == "Which fruits do you want?")
    #expect(question.choices.map(\.label) == ["Apple", "Banana", "Cherry", "Type something", "Chat about this"])
    #expect(question.choices.map(\.isChecked) == [true, false, true, false, nil])
    #expect(question.choices[0].detail == "Pro: crisp; Con: mealy")

    // The review page has no footer hint.
    let review = ClaudeScreen(lines: [
      "←  ☒ Fruits  ✔ Submit  →",
      "",
      "Review your answers",
      "",
      " ● Which fruits do you want?",
      "   → Apple, Cherry",
      "",
      "❯ 1. Submit answers",
      "  2. Cancel",
    ])
    #expect(!review.isMultiSelect)
    #expect(review.prompt == "Review your answers")
    #expect(review.choices.map(\.label) == ["Submit answers", "Cancel"])
  }

  /// Captured from Claude Code 2.1.337 after answering four questions: the
  /// heading is 13 lines above the bottom, past where the parser used to look,
  /// so the phone showed no Submit card.
  @Test func aTallReviewPageStillOffersSubmit() {
    let review = ClaudeScreen(lines: [
      "❯ This is a scratch QA session for testing a UI.",
      "",
      "────────────────────────────────────────",
      "←  ☒ Lunch  ☒ Music  ☒ Weather  ☒ Travel  ✔ Submit  →",
      "",
      "Review your answers",
      "",
      " ● Pick where you want to eat lunch today. Which option works best for you?",
      "   → Sandwich shop",
      " │ ● Choose the music you want playing during this session. Which genre do you prefer?",
      "   → Ambient",
      " ● Decide how the weather should affect today's plans. Which approach do you want?",
      "   → Stay indoors",
      " │ ● Select the travel option you would take for an upcoming trip. Which mode do you prefer?",
      "   → Drive",
      "",
      "❯ 1. Submit answers",
      "  2. Cancel",
    ])
    #expect(review.prompt == "Review your answers")
    #expect(review.choices.map(\.label) == ["Submit answers", "Cancel"])

    // The words alone in old output, with no review page open, are not a prompt.
    let output = ClaudeScreen(lines: [
      "Review your answers",
      "⏺ Done. 1. Submit answers was picked.",
      "",
      "❯ ",
      "  ⏵⏵ bypass permissions on (shift+tab to cycle)",
    ])
    #expect(output.choices.isEmpty)
  }

  @Test func aWrappedPromptIsReadWhole() {
    let screen = ClaudeScreen(lines: [
      "Earlier output",
      "",
      "You picked A and C, then chose to clarify instead of submitting. What do",
      "you want to clarify?",
      "",
      "❯ 1. Just testing",
      "  2. Question was unclear",
      "Enter to select · ↑/↓ to navigate · Esc to cancel",
    ])
    #expect(
      screen.prompt == "You picked A and C, then chose to clarify instead of submitting. What do you want to clarify?")
  }

  @Test func aBarredPromptDropsItsBar() {
    let screen = ClaudeScreen(lines: [
      "←  ☐ Priorities  ✔ Submit  →",
      "",
      "│ Which features should we prioritize for the next release, given limited",
      "│ engineering time?",
      "",
      "❯ 1. [ ] Push",
      "  2. [ ] Voice",
      "Enter to select · ↑/↓ to navigate · Esc to cancel",
    ])
    #expect(
      screen.prompt == "Which features should we prioritize for the next release, given limited engineering time?")
  }

  @Test func aBusyScreenCarriesClaudesLiveStatusLine() {
    let busy = ClaudeScreen(lines: [
      "  Bash(make test)",
      "  ⎿ \u{a0}Running…",
      "",
      "· Lollygagging… (29s · ↓ 2.5k tokens)",
      "",
      "────────────────────────────────────────",
      "❯\u{a0}",
      "────────────────────────────────────────",
      "  ⏵⏵ bypass permissions on (shift+tab to cycle) · esc to interrupt",
    ])
    #expect(busy.isBusy)
    #expect(busy.activity == "Lollygagging… · 29s · ↓ 2.5k tokens")
    func activity(_ line: String) -> String? {
      ClaudeScreen(lines: [line, "❯\u{a0}", "  ⏵⏵ bypass permissions on · esc to interrupt"]).activity
    }
    #expect(activity("✻ Thinking… (3s · esc to interrupt)") == "Thinking… · 3s")
    #expect(activity("· item in a list (note)") == nil)
    #expect(activity("⏺ Bash(make)") == nil)

    let idle = ClaudeScreen(lines: [
      "✻ Worked for 2m 3s (old line)",
      "❯\u{a0}",
      "  ⏵⏵ bypass permissions on (shift+tab to cycle)",
    ])
    #expect(!idle.isBusy)
    #expect(idle.activity == nil)
  }

  @Test func numberedOutputWithoutAPromptIsNotAChoice() {
    let screen = ClaudeScreen(lines: ["Steps:", "1. Build", "2. Test", "  ⏵⏵ accept edits on (shift+tab to cycle)"])
    #expect(screen.choices.isEmpty)
    #expect(screen.mode == .acceptEdits)
  }

  @Test func inputCommandsAreQuoted() {
    let commands = RemoteCommandBuilder(cliPath: "/bin/supacode")
    #expect(
      commands.claudeInput(surfaceID: "S", text: "it's done")
        == "'/bin/supacode' 'remote' 'input' '--surface' 'S' '--text' 'it'\\''s done' '--timeout' '10'")
    #expect(
      commands.claudeKey(surfaceID: "S", key: .shiftTab)
        == "'/bin/supacode' 'remote' 'input' '--surface' 'S' '--key' 'shift-tab' '--timeout' '10'")
    #expect(
      commands.claudeKey(surfaceID: "S", key: .right)
        == "'/bin/supacode' 'remote' 'input' '--surface' 'S' '--key' 'right' '--timeout' '10'")
    #expect(
      commands.claudeSession(surfaceID: "S", since: 42)
        == "'/bin/supacode' 'remote' 'claude' '--surface' 'S' '--since' '42' '--timeout' '10'")
    #expect(
      commands.claudeFollow(surfaceID: "S", since: 42)
        == "'/bin/supacode' 'remote' 'claude' '--surface' 'S' '--since' '42' '--timeout' '10' '--follow'")
    #expect(
      commands.claudeFollow(surfaceID: "S", since: nil)
        == "'/bin/supacode' 'remote' 'claude' '--surface' 'S' '--timeout' '10' '--follow'")
  }
}
// swiftlint:enable line_length
