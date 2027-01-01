import Foundation
import SupacodeRemoteKit

/// Fork (remote voice): starts a session in a new, randomly named worktree.
/// The repository "+", Siri and the voice screen all go through here.
struct SessionLauncher: Sendable {
  struct Request: Equatable, Sendable {
    var repositoryID: String
    /// Typed into the worktree's first tab. Blank leaves a plain shell, unless
    /// there is a prompt, which always needs Claude.
    var startCommand: String
    /// Claude's first message.
    var prompt: String?
  }

  /// Where a launch stopped. Reads as the error behind it.
  struct Failure: LocalizedError {
    enum Stage: Equatable, Sendable {
      /// Nothing was created on the Mac.
      case prompt
      /// The Mac was asked for a worktree and may have made one.
      case worktree
      /// The worktree exists; the start command didn't reach it.
      case start(worktreeID: String)
    }

    var stage: Stage
    var underlying: any Error
    var errorDescription: String? { underlying.localizedDescription }
  }

  static let promptFileName = "prompt.txt"

  /// `RemoteClient.run`.
  var run: @Sendable (_ command: String, HostConfig) async throws -> String

  /// Returns the new worktree's ID, as snapshots spell it. Never retries: a
  /// timeout after the Mac took the request would make a second worktree.
  ///
  /// The prompt goes to the Mac as a file before the worktree is made. A failed
  /// upload then leaves nothing behind, and a long prompt isn't typed into a
  /// terminal whose setup script is still running, which drops long lines.
  func launch(_ request: Request, on host: HostConfig, promptID: UUID = UUID()) async throws -> String {
    let prompt = request.prompt?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    var promptPath: String?
    if !prompt.isEmpty {
      promptPath = try await staged(.prompt) {
        try await AttachmentClient.uploadChunks(Data(prompt.utf8), name: Self.promptFileName) { offset, total, base64 in
          try await run(
            host.commands.upload(
              surfaceID: promptID.uuidString, name: Self.promptFileName, offset: offset, total: total, base64: base64),
            host)
        }
      }
    }
    // `--random`: never the Mac's branch-name prompt.
    let create = host.commands.newWorktree(
      .init(repositoryID: request.repositoryID, branch: nil, base: nil, fetch: true, pin: false, random: true))
    let worktreeID = try await staged(.worktree) {
      NewWorktreeFeature.snapshotWorktreeID(fromOutput: try await run(create, host))
    }
    let start = Self.startCommand(request.startCommand, promptPath: promptPath)
    if !start.isEmpty {
      // The first tab already exists when the CLI returns, and typing there
      // (rather than a new tab) runs after the setup script.
      _ = try await staged(.start(worktreeID: worktreeID)) {
        try await run(host.commands.sendToFocusedTab(worktreeID: worktreeID, text: start), host)
      }
    }
    return worktreeID
  }

  private func staged<Value>(_ stage: Failure.Stage, _ work: () async throws -> Value) async throws -> Value {
    do {
      return try await work()
    } catch {
      throw Failure(stage: stage, underlying: error)
    }
  }

  /// A command that starts Claude Code opens as chat, not a terminal.
  static func runsClaude(_ command: String) -> Bool {
    command.trimmingCharacters(in: .whitespaces).hasPrefix("claude")
  }

  /// The line to type. With a prompt, Claude reads it from the uploaded file;
  /// `--` keeps a prompt that starts with a dash from being taken as an option.
  static func startCommand(_ command: String, promptPath: String?) -> String {
    let command = command.trimmingCharacters(in: .whitespacesAndNewlines)
    guard let promptPath else { return command }
    // An argument can only follow a plain `claude …`, not a pipeline or a list.
    let takesPrompt = runsClaude(command) && !command.contains { "|&;<>#\n".contains($0) }
    let base = takesPrompt ? command : QuickWorktreeSettings.defaultStartCommand
    return "\(base) -- \"$(cat \(RemoteCommandBuilder.quote(promptPath)))\""
  }
}
