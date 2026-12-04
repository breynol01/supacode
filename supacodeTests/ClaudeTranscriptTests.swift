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
        .tool(ClaudeToolCall(id: "t1", name: "Bash", summary: "Build the app", status: .failed, result: "error: missing file")),
        .assistant(id: "a3", text: "First part.\n\nSecond part."),
        .note(id: "u3", text: "/model sonnet"),
        .compacted(id: "s1"),
      ])
    #expect(transcript.lastUserText == "Fix the build")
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

    let busy = ClaudeScreen(lines: ["✻ Working… (12s · esc to interrupt)", "  ⏵⏵ bypass permissions on (shift+tab to cycle)"])
    #expect(busy.mode == .bypass)
    #expect(busy.isBusy)
    #expect(busy.choices.isEmpty)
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
        == "'/bin/supacode' 'remote' 'input' '--surface' 'S' '--text' 'it'\\''s done'")
    #expect(commands.claudeKey(surfaceID: "S", key: .shiftTab) == "'/bin/supacode' 'remote' 'input' '--surface' 'S' '--key' 'shift-tab'")
    #expect(commands.claudeSession(surfaceID: "S", since: 42) == "'/bin/supacode' 'remote' 'claude' '--surface' 'S' '--since' '42'")
  }
}
// swiftlint:enable line_length
