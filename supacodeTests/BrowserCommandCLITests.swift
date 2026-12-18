import ConcurrencyExtras
import Foundation
import Testing

@testable import supacode

/// Fork (agent browser access): drives the bundled `supacode browser …` and
/// `supacode mcp` commands against a fixture socket, the same way
/// `RemoteCommandCLITests` does.
@MainActor
@Suite(.serialized)
struct BrowserCommandCLITests {
  private struct Run {
    let standardOutput: String
    let standardError: String
    let exitCode: Int32
  }

  private enum Reply {
    case rows([[String: String]])
    case object([String: String])
    case failure(String)
  }

  private struct Fixture {
    let socketPath: String
    let resources: LockIsolated<[String]>
    let parameters: LockIsolated<[[String: String]]>
  }

  private static let surfaceID = "11111111-2222-3333-4444-555555555555"
  private static let paneID = "AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE"

  @Test(.timeLimit(.minutes(3)))
  func listPrintsPanesScopedToTheCallersSurface() async throws {
    let rows = [["id": Self.paneID, "url": "https://example.com/", "title": "Example\tDomain", "focused": "1"]]
    try await withFixture(reply: .rows(rows)) { fixture in
      let run = try await Self.runCLI(["browser", "list"], fixture: fixture)
      #expect(run.exitCode == 0, "CLI failed: \(run.standardError)")
      #expect(run.standardOutput == "\(Self.paneID)\thttps://example.com/\tExample Domain\n")
      #expect(fixture.resources.value == [BrowserAutomation.Query.panes])
      #expect(fixture.parameters.value == [[BrowserAutomation.Param.surfaceID: Self.surfaceID]])
    }
  }

  @Test(.timeLimit(.minutes(3)))
  func navigateForwardsTheURLAndPaneAndPrintsTheLandingURL() async throws {
    let reply = ["id": Self.paneID, "url": "https://example.com/landed", "title": "Landed"]
    try await withFixture(reply: .object(reply)) { fixture in
      let run = try await Self.runCLI(
        ["browser", "navigate", "https://example.com/next", "-p", Self.paneID], fixture: fixture)
      #expect(run.exitCode == 0, "CLI failed: \(run.standardError)")
      #expect(run.standardOutput == "https://example.com/landed\n")
      #expect(fixture.resources.value == [BrowserAutomation.Query.navigate])
      #expect(
        fixture.parameters.value == [
          [
            BrowserAutomation.Param.surfaceID: Self.surfaceID,
            BrowserAutomation.Param.pane: Self.paneID,
            BrowserAutomation.Param.url: "https://example.com/next",
          ]
        ])
    }
  }

  @Test(.timeLimit(.minutes(3)))
  func textAndInfoPrintThePage() async throws {
    let reply = ["id": Self.paneID, "url": "https://example.com/", "title": "Example", "text": "Hello\nworld"]
    try await withFixture(reply: .object(reply)) { fixture in
      let text = try await Self.runCLI(["browser", "text"], fixture: fixture)
      #expect(text.exitCode == 0, "CLI failed: \(text.standardError)")
      #expect(text.standardOutput == "Hello\nworld\n")

      let info = try await Self.runCLI(["browser", "info"], fixture: fixture)
      #expect(info.exitCode == 0, "CLI failed: \(info.standardError)")
      #expect(
        info.standardOutput == """
          id: \(Self.paneID)
          url: https://example.com/
          title: Example
          loading: no

          """
      )
      #expect(fixture.resources.value == [BrowserAutomation.Query.text, BrowserAutomation.Query.info])
    }
  }

  @Test(.timeLimit(.minutes(3)))
  func evalSendsTheScriptAndPrintsTheJSONResult() async throws {
    try await withFixture(reply: .object(["result": #"{"count":2}"#])) { fixture in
      let run = try await Self.runCLI(["browser", "eval", "return {count: 2}"], fixture: fixture)
      #expect(run.exitCode == 0, "CLI failed: \(run.standardError)")
      #expect(run.standardOutput == "{\"count\":2}\n")
      #expect(fixture.resources.value == [BrowserAutomation.Query.evaluate])
      #expect(fixture.parameters.value.first?[BrowserAutomation.Param.script] == "return {count: 2}")
    }
  }

  @Test(.timeLimit(.minutes(3)))
  func explicitWorktreeReplacesTheSurfaceScope() async throws {
    try await withFixture(reply: .object(["id": Self.paneID])) { fixture in
      let run = try await Self.runCLI(["browser", "info", "-w", "%2Ftmp%2Frepo"], fixture: fixture)
      #expect(run.exitCode == 0, "CLI failed: \(run.standardError)")
      #expect(fixture.parameters.value == [[BrowserAutomation.Param.worktreeID: "%2Ftmp%2Frepo"]])
    }
  }

  @Test(.timeLimit(.minutes(3)))
  func missingScopeNeverReachesTheApp() async throws {
    try await withFixture(reply: .rows([])) { fixture in
      let run = try await Self.runCLI(["browser", "list"], fixture: fixture, surfaceID: nil)
      #expect(run.exitCode != 0)
      #expect(run.standardError.contains("Missing worktree scope"))
      #expect(fixture.resources.value.isEmpty)
    }
  }

  @Test(.timeLimit(.minutes(3)))
  func appRefusalIsSurfaced() async throws {
    let message = BrowserAutomation.Failure.paneNotFound(Self.paneID).message
    try await withFixture(reply: .failure(message)) { fixture in
      let run = try await Self.runCLI(["browser", "text", "-p", Self.paneID], fixture: fixture)
      #expect(run.exitCode != 0)
      #expect(run.standardError.contains("in this worktree"))
    }
  }

  @Test(.timeLimit(.minutes(3)))
  func screenshotWritesThePNG() async throws {
    let png = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
    let path = NSTemporaryDirectory() + "supacode-browser-test-\(UUID().uuidString).png"
    defer { try? FileManager.default.removeItem(atPath: path) }
    try await withFixture(reply: .object(["png": png.base64EncodedString()])) { fixture in
      let run = try await Self.runCLI(["browser", "screenshot", "-o", path], fixture: fixture)
      #expect(run.exitCode == 0, "CLI failed: \(run.standardError)")
      #expect(run.standardOutput == "\(path)\n")
      #expect(FileManager.default.contents(atPath: path) == png)
    }
  }

  @Test(.timeLimit(.minutes(3)))
  func mcpServerListsToolsAndCallsThroughTheSameQueries() async throws {
    let reply = ["id": Self.paneID, "url": "https://example.com/landed", "title": "Landed"]
    let input = [
      #"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-03-26"}}"#,
      #"{"jsonrpc":"2.0","method":"notifications/initialized"}"#,
      #"{"jsonrpc":"2.0","id":2,"method":"tools/list"}"#,
      #"{"jsonrpc":"2.0","id":"three","method":"tools/call","params":"#
        + #"{"name":"browser_navigate","arguments":{"url":"example.com/next"}}}"#,
      #"{"jsonrpc":"2.0","id":4,"method":"resources/list"}"#,
    ].joined(separator: "\n")
    try await withFixture(reply: .object(reply)) { fixture in
      let run = try await Self.runCLI(["mcp"], fixture: fixture, input: input + "\n")
      #expect(run.exitCode == 0, "CLI failed: \(run.standardError)")
      let replies = try run.standardOutput.split(separator: "\n").map { line in
        let object = try JSONSerialization.jsonObject(with: Data(line.utf8))
        return try #require(object as? [String: Any])
      }
      // The notification gets no reply.
      try #require(replies.count == 4)

      let initialized = try #require(replies[0]["result"] as? [String: Any])
      #expect(replies[0]["id"] as? Int == 1)
      #expect(initialized["protocolVersion"] as? String == "2025-03-26")
      #expect((initialized["capabilities"] as? [String: Any])?["tools"] != nil)

      let tools = try #require((replies[1]["result"] as? [String: Any])?["tools"] as? [[String: Any]])
      #expect(
        tools.compactMap { $0["name"] as? String } == [
          "browser_list", "browser_info", "browser_read_text", "browser_snapshot", "browser_navigate",
          "browser_screenshot", "browser_evaluate",
        ])

      #expect(replies[2]["id"] as? String == "three")
      let called = try #require(replies[2]["result"] as? [String: Any])
      #expect(called["isError"] as? Bool == false)
      let content = try #require((called["content"] as? [[String: Any]])?.first)
      #expect((content["text"] as? String)?.contains("https://example.com/landed") == true)
      #expect(fixture.resources.value == [BrowserAutomation.Query.navigate])
      #expect(
        fixture.parameters.value == [
          [
            BrowserAutomation.Param.surfaceID: Self.surfaceID,
            BrowserAutomation.Param.url: "example.com/next",
          ]
        ])

      let unknown = try #require(replies[3]["error"] as? [String: Any])
      #expect(unknown["code"] as? Int == -32601)
    }
  }

  @Test(.timeLimit(.minutes(3)))
  func mcpToolFailureIsAToolErrorNotAProtocolError() async throws {
    let message = BrowserAutomation.Failure.noBrowserPane.message
    let input = #"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"browser_read_text"}}"#
    try await withFixture(reply: .failure(message)) { fixture in
      let run = try await Self.runCLI(["mcp"], fixture: fixture, input: input + "\n")
      #expect(run.exitCode == 0, "CLI failed: \(run.standardError)")
      let object = try JSONSerialization.jsonObject(with: Data(run.standardOutput.utf8))
      let reply = try #require(object as? [String: Any])
      let result = try #require(reply["result"] as? [String: Any])
      #expect(result["isError"] as? Bool == true)
      let content = try #require((result["content"] as? [[String: Any]])?.first)
      #expect(content["text"] as? String == message)
    }
  }

  // MARK: - Fixture.

  private func withFixture(reply: Reply, body: (Fixture) async throws -> Void) async throws {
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
      case .rows(let rows):
        AgentHookSocketServer.sendQueryResponse(clientFD: clientFD, data: rows)
      case .object(let object):
        let payload = (try? JSONSerialization.data(withJSONObject: object)) ?? Data("{}".utf8)
        AgentHookSocketServer.sendJSONResponse(clientFD: clientFD, payload: payload)
      case .failure(let error):
        AgentHookSocketServer.sendCommandResponse(clientFD: clientFD, ok: false, error: error)
      }
    }
    defer {
      server.shutdown()
      try? FileManager.default.removeItem(atPath: directory)
    }
    try await body(Fixture(socketPath: socketPath, resources: resources, parameters: parameters))
  }

  private static func runCLI(
    _ arguments: [String],
    fixture: Fixture,
    surfaceID: String? = BrowserCommandCLITests.surfaceID,
    input: String? = nil
  ) async throws -> Run {
    let executableURL = try #require(Bundle.main.resourceURL?.appending(path: "bin/supacode"))
    try #require(FileManager.default.fileExists(atPath: executableURL.path(percentEncoded: false)))
    let process = Process()
    let output = Pipe()
    let error = Pipe()
    process.executableURL = executableURL
    process.arguments = arguments + ["--timeout", "30"]
    // The host may itself run inside a Supacode terminal; never inherit its ids.
    var environment = ProcessInfo.processInfo.environment.filter { !$0.key.hasPrefix("SUPACODE_") }
    environment["SUPACODE_SOCKET_PATH"] = fixture.socketPath
    environment["SUPACODE_SURFACE_ID"] = surfaceID
    process.environment = environment
    if let input {
      let inputPipe = Pipe()
      inputPipe.fileHandleForWriting.write(Data(input.utf8))
      try inputPipe.fileHandleForWriting.close()
      process.standardInput = inputPipe
    } else {
      process.standardInput = FileHandle.nullDevice
    }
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
