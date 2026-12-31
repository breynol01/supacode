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

  /// Fork (remote widget).
  @Test(.timeLimit(.minutes(3)))
  func registerDeviceForwardsTheWidgetKind() async throws {
    try await withFixture(reply: .command(succeeded: true, id: nil, error: nil)) { cli, _, parameters in
      let run = try await cli(["remote", "register-device", "--token", "ab", "--kind", "widget"])
      #expect(run.exitCode == 0, "CLI failed: \(run.standardError)")
      #expect(parameters.value.first?[RemoteProtocol.Param.kind] == RemotePushTarget.widget.rawValue)
      let unknown = try await cli(["remote", "register-device", "--token", "ab", "--kind", "watch"])
      #expect(unknown.exitCode != 0)
      #expect(parameters.value.count == 1)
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

  @Test(.timeLimit(.minutes(3)))
  func claudePassesACappedPatchOnlyToolUseResult() async throws {
    let surfaceID = UUID().uuidString
    let sessionID = UUID().uuidString
    let configDirectory = URL(fileURLWithPath: "/tmp/supacode-claude-\(UUID().uuidString)")
    let sessions = configDirectory.appending(path: "sessions")
    let project = configDirectory.appending(path: "projects/-repo")
    try FileManager.default.createDirectory(at: sessions, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
    // The CLI finds the session through a live process carrying the surface ID.
    let agent = Process()
    agent.executableURL = FakeClaudeAgent.sleep
    agent.arguments = ["300"]
    agent.environment = ["SUPACODE_SURFACE_ID": surfaceID]
    try agent.run()
    defer {
      agent.terminate()
      try? FileManager.default.removeItem(at: configDirectory)
    }
    let session: [String: Any] = ["pid": agent.processIdentifier, "sessionId": sessionID, "startedAt": 1]
    try JSONSerialization.data(withJSONObject: session).write(to: sessions.appending(path: "1.json"))

    func line(_ uuid: String, result: [String: Any]) -> [String: Any] {
      [
        "type": "user", "uuid": uuid, "toolUseResult": result,
        "message": [
          "role": "user",
          "content": [["type": "tool_result", "tool_use_id": uuid, "content": "ok"]],
        ],
      ]
    }
    let longLine = "+" + String(repeating: "x", count: 600)
    let transcript: [[String: Any]] = [
      line(
        "big",
        result: [
          "originalFile": "whole file",
          "structuredPatch": [
            [
              "oldStart": 3, "oldLines": 0, "newStart": 3, "newLines": 300,
              "lines": [longLine] + Array(repeating: "+a", count: 299),
            ],
            ["oldStart": 900, "newStart": 1200, "lines": Array(repeating: "-b", count: 200)],
            ["oldStart": 2000, "newStart": 2100, "lines": ["+dropped"]],
          ],
        ]),
      line(
        "small",
        result: [
          "filePath": "/repo/a.swift",
          "structuredPatch": [["oldStart": 1, "newStart": 1, "lines": ["-a", "+b"]]],
        ]),
      line("empty", result: ["structuredPatch": [[String: Any]]()]),
      line("bash", result: ["stdout": "ok", "stderr": ""]),
    ]
    var jsonl = Data()
    for entry in transcript {
      jsonl.append(try JSONSerialization.data(withJSONObject: entry))
      jsonl.append(0x0A)
    }
    try jsonl.write(to: project.appending(path: "\(sessionID).jsonl"))

    try await withFixture(
      reply: .command(succeeded: false, id: nil, error: "no tab"),
      environment: ["CLAUDE_CONFIG_DIR": configDirectory.path(percentEncoded: false)]
    ) { cli, _, _ in
      let run = try await cli(["remote", "claude", "--surface", surfaceID])
      #expect(run.exitCode == 0, "CLI failed: \(run.standardError)")
      let output = try #require(
        try JSONSerialization.jsonObject(with: Data(run.standardOutput.utf8)) as? [String: Any])
      let lines = try #require(output["lines"] as? [[String: Any]])
      try #require(lines.count == 4)

      let big = try #require(lines[0]["toolUseResult"] as? [String: Any])
      #expect(Set(big.keys) == ["structuredPatch", "truncated"])
      #expect(big["truncated"] as? Bool == true)
      let hunks = try #require(big["structuredPatch"] as? [[String: Any]])
      try #require(hunks.count == 2)
      #expect(Set(hunks[0].keys) == ["lines", "oldStart", "newStart"])
      let first = try #require(hunks[0]["lines"] as? [String])
      #expect(first.count == 300)
      #expect(first[0] == String(longLine.prefix(500)) + "…")
      #expect(first[1] == "+a")
      #expect((hunks[1]["lines"] as? [String])?.count == 100)
      #expect(hunks[1]["oldStart"] as? Int == 900)
      #expect(hunks[1]["newStart"] as? Int == 1200)

      let small = try #require(lines[1]["toolUseResult"] as? [String: Any])
      #expect(Set(small.keys) == ["structuredPatch"])
      let smallHunks = try #require(small["structuredPatch"] as? [[String: Any]])
      #expect(smallHunks.count == 1)
      #expect(smallHunks.first?["lines"] as? [String] == ["-a", "+b"])

      #expect(lines[2]["toolUseResult"] == nil)
      #expect(lines[3]["toolUseResult"] == nil)
    }
  }

  /// #113: a wedged zmx must not hold a one-shot read past its `--timeout`.
  @Test(.timeLimit(.minutes(3)))
  func claudeGivesUpOnAWedgedZmxWithinItsTimeout() async throws {
    let directory = URL(fileURLWithPath: "/tmp/supacode-zmx-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let pidFile = directory.appending(path: "pid")
    let fakeZmx = directory.appending(path: "zmx")
    let script = "#!/bin/sh\necho $$ > '\(pidFile.path(percentEncoded: false))'\nexec /bin/sleep 300\n"
    try Data(script.utf8).write(to: fakeZmx)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fakeZmx.path(percentEncoded: false))
    let attachInfo = try JSONSerialization.data(withJSONObject: [
      "zmxPath": fakeZmx.path(percentEncoded: false),
      "zmxDir": directory.path(percentEncoded: false),
      "sessionName": "wedged",
    ])

    try await withFixture(
      reply: .json(attachInfo),
      environment: ["CLAUDE_CONFIG_DIR": directory.path(percentEncoded: false)]
    ) { cli, _, _ in
      let started = ContinuousClock.now
      let run = try await cli(["remote", "claude", "--surface", UUID().uuidString, "--timeout", "1"])
      let elapsed = ContinuousClock.now - started

      #expect(run.exitCode == 75, "stderr: \(run.standardError)")
      #expect(run.standardError.contains("zmx screen"))
      #expect(elapsed < .seconds(10))
      let pidText = try String(contentsOf: pidFile, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
      let pid = try #require(Int32(pidText))
      #expect(kill(pid, 0) == -1)
    }
  }

  // MARK: - Fixture.

  private func withFixture(
    reply: Reply,
    environment: [String: String] = [:],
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
      { try await Self.runCLI(arguments: $0, socketPath: socketPath, environment: environment) },
      resources,
      parameters
    )
  }

  private static func runCLI(
    arguments: [String], socketPath: String, environment: [String: String]
  ) async throws -> Run {
    let executableURL = try #require(Bundle.main.resourceURL?.appending(path: "bin/supacode"))
    try #require(FileManager.default.fileExists(atPath: executableURL.path(percentEncoded: false)))
    let process = Process()
    let output = Pipe()
    let error = Pipe()
    process.executableURL = executableURL
    process.arguments = arguments.contains("--timeout") ? arguments : arguments + ["--timeout", "30"]
    process.environment = ProcessInfo.processInfo.environment.merging(
      environment.merging(["SUPACODE_SOCKET_PATH": socketPath], uniquingKeysWith: { _, fixture in fixture }),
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

/// A stand-in `claude` process. The CLI reads a session's surface from the
/// process environment (`KERN_PROCARGS2`), which macOS hides for Apple platform
/// binaries such as `/bin/sleep`; an ad-hoc signed copy exposes it.
private nonisolated enum FakeClaudeAgent {
  static let sleep: URL = {
    let url = FileManager.default.temporaryDirectory.appending(path: "supacode-fake-claude-\(UUID().uuidString)")
    try? FileManager.default.copyItem(at: URL(fileURLWithPath: "/bin/sleep"), to: url)
    let sign = Process()
    sign.executableURL = URL(fileURLWithPath: "/usr/bin/codesign")
    sign.arguments = ["--force", "--sign", "-", url.path(percentEncoded: false)]
    sign.standardOutput = FileHandle.nullDevice
    sign.standardError = FileHandle.nullDevice
    try? sign.run()
    sign.waitUntilExit()
    return url
  }()
}
