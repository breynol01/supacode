import ConcurrencyExtras
import Foundation
import Testing

@testable import supacode

/// Drives the bundled `supacode` binary against a fixture socket to cover which
/// worktree a tab / pane command lands on. Serialized because every case waits
/// on fixture replies delivered on the main actor.
@MainActor
@Suite(.serialized)
struct TabOwnerCLITests {
  private struct Run {
    let standardError: String
    let exitCode: Int32
  }

  nonisolated private static let focusedWorktree = "%2Ftmp%2Frepo%2Ffocused"
  nonisolated private static let owningWorktree = "%2Ftmp%2Frepo%2Fowner"
  nonisolated private static let tabID = "11111111-1111-1111-1111-111111111111"
  nonisolated private static let paneID = "22222222-2222-2222-2222-222222222222"
  nonisolated private static let focusedTabID = "33333333-3333-3333-3333-333333333333"

  @Test(.timeLimit(.minutes(3)))
  func tabWithoutWorktreeTargetsOwningWorktree() async throws {
    try await withFixture { cli, queries, commands in
      let run = try await cli(["tab", "rename", "-t", Self.tabID, "--title", "review"])
      #expect(run.exitCode == 0, "CLI failed: \(run.standardError)")
      #expect(queries.value == ["owner:\(Self.tabID)"])
      #expect(commands.value.count == 1)
      #expect(commands.value.first?.contains("worktree/\(Self.owningWorktree)/tab/\(Self.tabID)/rename") == true)
    }
  }

  @Test(.timeLimit(.minutes(3)))
  func paneWithoutWorktreeTargetsOwningWorktree() async throws {
    try await withFixture { cli, queries, commands in
      let run = try await cli(["pane", "zoom", "-p", Self.paneID])
      #expect(run.exitCode == 0, "CLI failed: \(run.standardError)")
      #expect(queries.value == ["owner:\(Self.paneID)"])
      #expect(commands.value.count == 1)
      #expect(commands.value.first?.contains("worktree/\(Self.owningWorktree)/") == true)
      #expect(commands.value.first?.contains(Self.paneID) == true)
    }
  }

  @Test(.timeLimit(.minutes(3)))
  func explicitWorktreeWinsOverOwner() async throws {
    try await withFixture { cli, queries, commands in
      let run = try await cli(
        ["tab", "rename", "-w", Self.focusedWorktree, "-t", Self.tabID, "--title", "review"])
      #expect(run.exitCode == 0, "CLI failed: \(run.standardError)")
      #expect(queries.value.isEmpty)
      #expect(commands.value.first?.contains("worktree/\(Self.focusedWorktree)/tab/\(Self.tabID)/rename") == true)
    }
  }

  @Test(.timeLimit(.minutes(3)))
  func noIDsFallBackToFocusedWorktree() async throws {
    try await withFixture { cli, queries, commands in
      let run = try await cli(["tab", "rename", "--title", "review"])
      #expect(run.exitCode == 0, "CLI failed: \(run.standardError)")
      #expect(queries.value == ["worktrees:", "tabs:"])
      #expect(
        commands.value.first?.contains("worktree/\(Self.focusedWorktree)/tab/\(Self.focusedTabID)/rename") == true)
    }
  }

  @Test(.timeLimit(.minutes(3)))
  func unownedTabFailsWithoutDispatching() async throws {
    try await withFixture { cli, _, commands in
      let unowned = "44444444-4444-4444-4444-444444444444"
      let run = try await cli(["tab", "rename", "-t", unowned, "--title", "review"])
      #expect(run.exitCode != 0)
      #expect(run.standardError.contains("No worktree has a tab or pane with ID \(unowned)"))
      #expect(commands.value.isEmpty)
    }
  }

  // MARK: - Fixture.

  /// `queries` records `resource:id-param`; `commands` records dispatched deeplinks.
  private func withFixture(
    body: (
      _ cli: ([String]) async throws -> Run,
      _ queries: LockIsolated<[String]>,
      _ commands: LockIsolated<[String]>
    ) async throws -> Void
  ) async throws {
    // The basename must stay `pid-<live pid>`: `SocketDiscovery.isAlive` rejects
    // any other shape and the CLI would then fall back to the running Supacode.
    let directory = "/tmp/supacode-cli-\(UUID().uuidString)"
    let socketPath = "\(directory)/pid-\(ProcessInfo.processInfo.processIdentifier)"
    let queries = LockIsolated<[String]>([])
    let commands = LockIsolated<[String]>([])
    let server = AgentHookSocketServer(socketPathOverride: socketPath)
    try #require(server.socketPath == socketPath)
    server.onQuery = { resource, params, clientFD in
      queries.withValue { $0.append("\(resource):\(params["id"] ?? "")") }
      let rows: [[String: String]]
      switch resource {
      case "owner":
        let owned = [Self.tabID, Self.paneID].contains(params["id"] ?? "")
        rows = owned ? [["id": Self.owningWorktree]] : []
      case "worktrees":
        rows = [["id": Self.owningWorktree], ["id": Self.focusedWorktree, "focused": "1"]]
      case "tabs":
        rows = [["id": Self.focusedTabID, "focused": "1"]]
      default:
        rows = []
      }
      AgentHookSocketServer.sendQueryResponse(clientFD: clientFD, data: rows)
    }
    server.onCommand = { url, clientFD in
      commands.withValue { $0.append(url.absoluteString) }
      AgentHookSocketServer.sendCommandResponse(clientFD: clientFD, ok: true)
    }
    defer {
      server.shutdown()
      try? FileManager.default.removeItem(atPath: directory)
    }

    try await body(
      { try await Self.runCLI(arguments: $0, socketPath: socketPath) },
      queries,
      commands
    )
  }

  private static func runCLI(arguments: [String], socketPath: String) async throws -> Run {
    let executableURL = try #require(Bundle.main.resourceURL?.appending(path: "bin/supacode"))
    try #require(FileManager.default.fileExists(atPath: executableURL.path(percentEncoded: false)))
    let process = Process()
    let error = Pipe()
    process.executableURL = executableURL
    process.arguments = arguments + ["--timeout", "30"]
    process.environment = ProcessInfo.processInfo.environment.merging(
      ["SUPACODE_SOCKET_PATH": socketPath],
      uniquingKeysWith: { _, fixture in fixture }
    )
    process.standardOutput = Pipe()
    process.standardError = error

    try await process.runToExit()

    return Run(
      standardError: String(bytes: error.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? "",
      exitCode: process.terminationStatus
    )
  }
}
