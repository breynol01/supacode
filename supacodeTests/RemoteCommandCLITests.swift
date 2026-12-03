import ConcurrencyExtras
import Foundation
import SupacodeRemoteKit
import Testing

@testable import supacode

/// Fork (remote companion): drives the bundled `supacode remote …` commands
/// against a fixture socket, the same way `WorktreeStatusCLITests` does.
@MainActor
@Suite(.serialized)
struct RemoteCommandCLITests {
  private struct Run {
    let standardOutput: String
    let standardError: String
    let exitCode: Int32
  }

  private enum Reply {
    case json(Data)
    case command(succeeded: Bool, id: String?, error: String?)
  }

  @Test(.timeLimit(.minutes(3)))
  func snapshotPrintsTheAppPayloadAsDecodableJSON() async throws {
    let snapshot = RemoteSnapshot(
      hostName: "Test Mac",
      generatedAt: Date(timeIntervalSince1970: 1_700_000_000),
      repositories: [
        RemoteRepository(
          id: "%2Frepo", name: "repo", path: "/repo", remoteHost: nil, isGitRepository: true,
          worktrees: [
            RemoteWorktree(
              id: "%2Frepo%2Ffeature", name: "feature", detail: "", status: .pinned,
              isFocused: true, isMissing: false,
              agents: [RemoteAgent(agent: "claude", displayName: "Claude Code", activity: .awaitingInput)],
              isWorking: false, hasError: false, backgroundCommands: [],
              tabs: [
                RemoteTab(
                  id: UUID().uuidString, title: "zsh", kind: .terminal, isFocused: true,
                  surfaceID: UUID().uuidString, agents: [])
              ]
            )
          ]
        )
      ]
    )
    let payload = try RemoteCoding.encoder().encode(snapshot)
    try await withFixture(reply: .json(payload)) { cli, resources, _ in
      let run = try await cli(["remote", "snapshot"])
      #expect(run.exitCode == 0, "CLI failed: \(run.standardError)")
      let decoded = try RemoteCoding.decoder().decode(RemoteSnapshot.self, from: Data(run.standardOutput.utf8))
      #expect(decoded == snapshot)
      #expect(resources.value == [RemoteProtocol.Query.snapshot])
    }
  }

  @Test(.timeLimit(.minutes(3)))
  func registerDeviceForwardsTokenEnvironmentAndName() async throws {
    try await withFixture(reply: .command(succeeded: true, id: nil, error: nil)) { cli, resources, parameters in
      let run = try await cli([
        "remote", "register-device", "--token", "abcdef0123", "--environment", "sandbox", "--name", "iPad",
      ])
      #expect(run.exitCode == 0, "CLI failed: \(run.standardError)")
      #expect(resources.value == [RemoteProtocol.Query.registerDevice])
      #expect(
        parameters.value == [
          [
            RemoteProtocol.Param.token: "abcdef0123",
            RemoteProtocol.Param.environment: "sandbox",
            RemoteProtocol.Param.deviceName: "iPad",
          ]
        ])
    }
  }

  @Test(.timeLimit(.minutes(3)))
  func invalidArgumentsNeverReachTheApp() async throws {
    try await withFixture(reply: .command(succeeded: true, id: nil, error: nil)) { cli, resources, _ in
      let badToken = try await cli(["remote", "register-device", "--token", "not-hex"])
      #expect(badToken.exitCode != 0)
      let badEnvironment = try await cli([
        "remote", "register-device", "--token", "ab", "--environment", "staging",
      ])
      #expect(badEnvironment.exitCode != 0)
      let badSurface = try await cli(["remote", "attach", "--surface", "nope"])
      #expect(badSurface.exitCode != 0)
      #expect(resources.value.isEmpty)
    }
  }

  @Test(.timeLimit(.minutes(3)))
  func attachSurfacesTheAppsRefusal() async throws {
    let error = "That terminal is no longer open on the Mac."
    try await withFixture(reply: .command(succeeded: false, id: nil, error: error)) { cli, _, parameters in
      let surfaceID = UUID().uuidString
      let run = try await cli(["remote", "attach", "--surface", surfaceID])
      #expect(run.exitCode != 0)
      #expect(run.standardError.contains("no longer open"))
      #expect(parameters.value == [[RemoteProtocol.Param.surfaceID: surfaceID]])
    }
  }

  @Test(.timeLimit(.minutes(3)))
  func pushTestReportsDeliveredCount() async throws {
    try await withFixture(reply: .command(succeeded: true, id: "2", error: nil)) { cli, _, _ in
      let run = try await cli(["remote", "push-test"])
      #expect(run.exitCode == 0, "CLI failed: \(run.standardError)")
      #expect(run.standardOutput == "delivered to 2 device(s)\n")
    }
  }

  // MARK: - Fixture.

  private func withFixture(
    reply: Reply,
    body: (
      _ cli: ([String]) async throws -> Run,
      _ resources: LockIsolated<[String]>,
      _ parameters: LockIsolated<[[String: String]]>
    ) async throws -> Void
  ) async throws {
    // Basename must stay `pid-<live pid>` so `SocketDiscovery.isAlive` accepts it.
    let directory = "/tmp/supacode-cli-\(UUID().uuidString)"
    let socketPath = "\(directory)/pid-\(ProcessInfo.processInfo.processIdentifier)"
    let resources = LockIsolated<[String]>([])
    let parameters = LockIsolated<[[String: String]]>([])
    let server = AgentHookSocketServer(socketPathOverride: socketPath)
    try #require(server.socketPath == socketPath)
    server.onQuery = { resource, params, clientFD in
      resources.withValue { $0.append(resource) }
      parameters.withValue { $0.append(params) }
      switch reply {
      case .json(let data):
        AgentHookSocketServer.sendJSONResponse(clientFD: clientFD, payload: data)
      case .command(let succeeded, let id, let error):
        AgentHookSocketServer.sendCommandResponse(clientFD: clientFD, ok: succeeded, error: error, resourceID: id)
      }
    }
    defer {
      server.shutdown()
      try? FileManager.default.removeItem(atPath: directory)
    }
    try await body(
      { try await Self.runCLI(arguments: $0, socketPath: socketPath) },
      resources,
      parameters
    )
  }

  private static func runCLI(arguments: [String], socketPath: String) async throws -> Run {
    let executableURL = try #require(Bundle.main.resourceURL?.appending(path: "bin/supacode"))
    try #require(FileManager.default.fileExists(atPath: executableURL.path(percentEncoded: false)))
    let process = Process()
    let output = Pipe()
    let error = Pipe()
    process.executableURL = executableURL
    process.arguments = arguments + ["--timeout", "30"]
    process.environment = ProcessInfo.processInfo.environment.merging(
      ["SUPACODE_SOCKET_PATH": socketPath],
      uniquingKeysWith: { _, fixture in fixture }
    )
    process.standardOutput = output
    process.standardError = error
    try await process.runToExit()
    return Run(
      standardOutput: String(bytes: output.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? "",
      standardError: String(bytes: error.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? "",
      exitCode: process.terminationStatus
    )
  }
}
