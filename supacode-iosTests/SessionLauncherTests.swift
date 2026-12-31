import ConcurrencyExtras
import Foundation
import SupacodeRemoteKit
import Testing

@testable import SupacodeRemote

/// Fork (remote voice): what starting a session runs on the Mac, and in which order.
struct SessionLauncherTests {
  static let host: HostConfig = {
    var host = HostConfig()
    host.hostname = "mac.local"
    host.username = "me"
    host.cliPath = "supacode"
    return host
  }()
  static let promptID = UUID(uuidString: "00000000-0000-0000-0000-0000000000AA")!
  static let path = "/Users/me/.supacode/remote-inbox/AA/prompt.txt"

  let commands = LockIsolated<[String]>([])

  private func launcher(failing: String? = nil) -> SessionLauncher {
    SessionLauncher { [commands] command, _ in
      commands.withValue { $0.append(command) }
      if let failing, command.contains(failing) { throw RemoteConnectionError.authenticationRejected }
      if command.contains("'upload'") { return Self.path }
      return command.contains("worktree-new") ? "Creating…\n/repo/feature" : ""
    }
  }

  private func launch(
    _ prompt: String?, command: String = "claude --permission-mode plan", failing: String? = nil
  ) async throws -> String {
    try await launcher(failing: failing).launch(
      .init(repositoryID: "%2Frepo", startCommand: command, prompt: prompt), on: Self.host, promptID: Self.promptID)
  }

  @Test func uploadsThePromptThenCreatesThenStartsClaudeWithIt() async throws {
    let prompt = "Fix the login retry"
    #expect(try await launch(prompt) == "%2Frepo%2Ffeature")
    let base64 = Data(prompt.utf8).base64EncodedString()
    #expect(
      commands.value == [
        "'supacode' 'remote' 'upload' '--surface' '\(Self.promptID.uuidString)' '--name' 'prompt.txt' "
          + "'--offset' '0' '--total' '19' '--data' '\(base64)'",
        "'supacode' 'repo' 'worktree-new' '-r' '%2Frepo' '--random' '--fetch' '--background'",
        "'supacode' 'tab' 'send' '-w' '%2Frepo%2Ffeature' '-i' "
          + "'claude --permission-mode plan -- \"$(cat '\\''\(Self.path)'\\'')\"' '--background'",
      ])
  }

  /// Only the path is ever typed, so nothing in the words can reach a shell.
  @Test(arguments: [
    "it's \"quoted\" $(touch /tmp/x) `id`", "--help me fix this", "line one\nline two",
    String(repeating: "long ", count: 1_000) + "end",
  ])
  func thePromptOnlyTravelsAsUploadedBytes(prompt: String) async throws {
    _ = try await launch(prompt)
    #expect(commands.value.count == 3)
    #expect(commands.value[0].contains(Data(prompt.utf8).base64EncodedString()))
    #expect(commands.value[1...].allSatisfy { !$0.contains(prompt) })
  }

  @Test(arguments: [nil, "", "  \n"])
  func withoutAPromptOnlyTheStartCommandIsTyped(prompt: String?) async throws {
    _ = try await launch(prompt)
    #expect(commands.value.count == 2)
    #expect(commands.value.last?.contains("'claude --permission-mode plan'") == true)
  }

  @Test func aFailedUploadMakesNoWorktree() async {
    await #expect { try await launch("hi", failing: "'upload'") } throws: {
      ($0 as? SessionLauncher.Failure)?.stage == .prompt
    }
    #expect(commands.value.count == 1)
  }

  @Test func aFailedCreateIsNotRetried() async {
    await #expect { try await launch("hi", failing: "worktree-new") } throws: {
      ($0 as? SessionLauncher.Failure)?.stage == .worktree
    }
    #expect(commands.value.filter { $0.contains("worktree-new") }.count == 1)
  }

  @Test func aFailedStartNamesTheWorktreeItLeft() async {
    await #expect { try await launch("hi", failing: "'send'") } throws: {
      ($0 as? SessionLauncher.Failure)?.stage == .start(worktreeID: "%2Frepo%2Ffeature")
        && $0.localizedDescription == RemoteConnectionError.authenticationRejected.localizedDescription
    }
  }

  @Test(arguments: [
    ("claude --model opus", "claude --model opus"),
    ("", QuickWorktreeSettings.defaultStartCommand),
    ("vim .", QuickWorktreeSettings.defaultStartCommand),
    ("claude; exec zsh", QuickWorktreeSettings.defaultStartCommand),
  ])
  func aPromptAlwaysGoesToClaude(command: String, base: String) {
    #expect(SessionLauncher.startCommand(command, promptPath: "/p.txt") == "\(base) -- \"$(cat '/p.txt')\"")
  }
}
