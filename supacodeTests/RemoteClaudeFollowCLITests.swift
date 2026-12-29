import ConcurrencyExtras
import Foundation
import SupacodeRemoteKit
import Testing

@testable import supacode

/// Fork (remote companion): `supacode remote claude --follow`, run as the
/// bundled binary against a fixture socket, a stand-in `zmx` that prints a
/// file as the screen, and a temporary Claude config directory.
@MainActor
@Suite(.serialized)
struct RemoteClaudeFollowCLITests {
  @Test(.timeLimit(.minutes(2)))
  func laterFramesCarryOnlyWhatChanged() async throws {
    let fixture = try Fixture()
    defer { fixture.tearDown() }
    try fixture.writeSession(id: "session-a", status: "busy")
    let transcript = try fixture.writeTranscript(session: "session-a", lines: [Self.user("u1"), Self.assistant("a1")])
    try fixture.writeScreen("one")
    let follow = try fixture.follow()

    let first = try await Self.frame(follow)
    #expect(first["sessionID"] as? String == "session-a")
    #expect(first["status"] as? String == "busy")
    #expect(Self.uuids(first) == ["u1", "a1"])
    #expect(first["offset"] as? Int == Self.size(transcript))
    #expect(first["screen"] as? [String] == ["one"])
    #expect(first["attachments"] == nil)

    // A new transcript line: no screen, since it didn't change.
    try Self.append(Self.assistant("a2"), to: transcript)
    let second = try await Self.frame(follow)
    #expect(Self.uuids(second) == ["a2"])
    #expect(second["offset"] as? Int == Self.size(transcript))
    #expect(second["screen"] == nil)
    #expect(second["attachments"] == nil)

    // A new screen: no transcript lines.
    try fixture.writeScreen("two")
    let third = try await Self.frame(follow)
    #expect(third["screen"] as? [String] == ["two"])
    #expect(Self.uuids(third).isEmpty)

    // A new status: neither.
    try fixture.writeSession(id: "session-a", status: "idle")
    let fourth = try await Self.frame(follow)
    #expect(fourth["status"] as? String == "idle")
    #expect(fourth["screen"] == nil)
    #expect(Self.uuids(fourth).isEmpty)
  }

  @Test(.timeLimit(.minutes(2)))
  func aNewSessionIsReadFromItsStartNotTheOldOffset() async throws {
    let fixture = try Fixture()
    defer { fixture.tearDown() }
    try fixture.writeSession(id: "session-a", status: "idle")
    let old = try fixture.writeTranscript(
      session: "session-a", lines: (0..<20).map { Self.assistant("old-\($0)") })
    try fixture.writeScreen("one")
    let follow = try fixture.follow(["--since", "\(Self.size(old))"])

    let first = try await Self.frame(follow)
    #expect(first["sessionID"] as? String == "session-a")
    #expect(Self.uuids(first).isEmpty)
    #expect(first["offset"] as? Int == Self.size(old))

    // `/clear`: a shorter transcript, so the old offset is past its end.
    let new = try fixture.writeTranscript(session: "session-b", lines: [Self.user("n1"), Self.assistant("n2")])
    #expect(Self.size(new) < Self.size(old))
    try fixture.writeSession(id: "session-b", status: "idle")
    let second = try await Self.frame(follow)
    #expect(second["sessionID"] as? String == "session-b")
    #expect(Self.uuids(second) == ["n1", "n2"])
    #expect(second["offset"] as? Int == Self.size(new))
  }

  @Test(.timeLimit(.minutes(2)))
  func anIdleFollowerHeartbeatsThenExitsAtItsLifetime() async throws {
    let fixture = try Fixture()
    defer { fixture.tearDown() }
    try fixture.writeScreen("one")
    let follow = try fixture.follow(["--heartbeat", "0.5", "--lifetime", "3"])

    let first = try await Self.frame(follow)
    #expect(first["sessionID"] == nil)
    #expect(first["screen"] as? [String] == ["one"])

    var heartbeats = 0
    while let line = await Self.line(follow.lines) {
      #expect(line.isEmpty, "expected only heartbeats, got \(line)")
      heartbeats += 1
    }
    #expect(heartbeats >= 2)
    for await _ in follow.exited {}
    try #require(!follow.process.isRunning)
    #expect(follow.process.terminationStatus == 0)
  }

  // MARK: - Fixture.

  private struct Follow {
    let process: Process
    let lines: AsyncStream<String>
    let exited: AsyncStream<Void>
  }

  private struct Fixture {
    let surface = UUID().uuidString
    let root: URL
    let socketDirectory: String
    let socketPath: String
    let server: AgentHookSocketServer
    /// Stands in for the Claude Code process: the CLI finds a session by the
    /// surface ID in a live process's environment.
    let claude = Process()
    let followers = LockIsolated<[Process]>([])

    init() throws {
      root = FileManager.default.temporaryDirectory.appending(path: "remote-claude-follow-\(UUID().uuidString)")
      for folder in ["claude/sessions", "claude/projects/project", "zmx", "outbox"] {
        try FileManager.default.createDirectory(at: root.appending(path: folder), withIntermediateDirectories: true)
      }
      let zmx = root.appending(path: "zmx/zmx")
      try Data("#!/bin/sh\ncat \"$ZMX_DIR/screen\"\n".utf8).write(to: zmx)
      try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: zmx.path)

      // Basename must stay `pid-<live pid>` so `SocketDiscovery.isAlive` accepts it.
      socketDirectory = "/tmp/supacode-cli-\(UUID().uuidString)"
      socketPath = "\(socketDirectory)/pid-\(ProcessInfo.processInfo.processIdentifier)"
      server = AgentHookSocketServer(socketPathOverride: socketPath)
      try #require(server.socketPath == socketPath)
      let attachInfo = try JSONSerialization.data(withJSONObject: [
        "zmxPath": zmx.path,
        "zmxDir": root.appending(path: "zmx").path,
        "sessionName": "session",
      ])
      server.onQuery = { _, _, clientFD in
        AgentHookSocketServer.sendJSONResponse(clientFD: clientFD, payload: attachInfo)
      }

      claude.executableURL = FakeClaudeAgent.sleep
      claude.arguments = ["600"]
      claude.environment = ["SUPACODE_SURFACE_ID": surface]
      claude.standardOutput = FileHandle.nullDevice
      claude.standardError = FileHandle.nullDevice
      try claude.run()
    }

    func tearDown() {
      for process in followers.value + [claude] where process.isRunning { process.terminate() }
      server.shutdown()
      try? FileManager.default.removeItem(at: root)
      try? FileManager.default.removeItem(atPath: socketDirectory)
    }

    func writeSession(id: String, status: String) throws {
      let session: [String: Any] = [
        "pid": claude.processIdentifier, "sessionId": id, "status": status, "startedAt": 1,
      ]
      try JSONSerialization.data(withJSONObject: session).write(
        to: root.appending(path: "claude/sessions/\(claude.processIdentifier).json"), options: .atomic)
    }

    func writeTranscript(session: String, lines: [String]) throws -> URL {
      let url = root.appending(path: "claude/projects/project/\(session).jsonl")
      try Data((lines.joined(separator: "\n") + "\n").utf8).write(to: url, options: .atomic)
      return url
    }

    func writeScreen(_ text: String) throws {
      try Data("\(text)\n".utf8).write(to: root.appending(path: "zmx/screen"), options: .atomic)
    }

    func follow(_ extra: [String] = []) throws -> Follow {
      let executableURL = try #require(Bundle.main.resourceURL?.appending(path: "bin/supacode"))
      try #require(FileManager.default.fileExists(atPath: executableURL.path(percentEncoded: false)))
      let process = Process()
      let output = Pipe()
      process.executableURL = executableURL
      process.arguments = ["remote", "claude", "--surface", surface, "--follow", "--timeout", "30"] + extra
      process.environment = ProcessInfo.processInfo.environment.merging(
        [
          "CLAUDE_CONFIG_DIR": root.appending(path: "claude").path,
          "SUPACODE_REMOTE_OUTBOX_DIR": root.appending(path: "outbox").path,
          "SUPACODE_SOCKET_PATH": socketPath,
        ],
        uniquingKeysWith: { _, fixture in fixture }
      )
      process.standardOutput = output
      process.standardError = FileHandle.nullDevice

      let (lines, lineContinuation) = AsyncStream<String>.makeStream()
      let pending = LockIsolated(Data())
      output.fileHandleForReading.readabilityHandler = { handle in
        let data = handle.availableData
        guard !data.isEmpty else {
          handle.readabilityHandler = nil
          lineContinuation.finish()
          return
        }
        pending.withValue { pending in
          pending.append(data)
          while let newline = pending.firstIndex(of: 0x0A) {
            lineContinuation.yield(String(bytes: pending[..<newline], encoding: .utf8) ?? "")
            pending.removeSubrange(...newline)
          }
        }
      }
      let (exited, exitContinuation) = AsyncStream<Void>.makeStream()
      process.terminationHandler = { _ in exitContinuation.finish() }
      try process.run()
      followers.withValue { $0.append(process) }
      return Follow(process: process, lines: lines, exited: exited)
    }
  }

  // MARK: - Helpers.

  /// The next output line; nil once the follower has exited. Iterators share
  /// the stream's buffer, so a fresh one per call loses nothing.
  private nonisolated static func line(_ lines: AsyncStream<String>) async -> String? {
    var iterator = lines.makeAsyncIterator()
    return await iterator.next()
  }

  /// The next JSON frame, heartbeats skipped.
  private static func frame(_ follow: Follow) async throws -> [String: Any] {
    while let line = await line(follow.lines) {
      guard !line.isEmpty else { continue }
      return try #require(try JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any])
    }
    throw FollowerExited()
  }

  private struct FollowerExited: Error {}

  private static func uuids(_ frame: [String: Any]) -> [String] {
    (frame["lines"] as? [[String: Any]] ?? []).compactMap { $0["uuid"] as? String }
  }

  private static func size(_ url: URL) -> Int {
    (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int) ?? -1
  }

  private static func append(_ line: String, to url: URL) throws {
    let handle = try FileHandle(forWritingTo: url)
    defer { try? handle.close() }
    try handle.seekToEnd()
    try handle.write(contentsOf: Data("\(line)\n".utf8))
  }

  private static func user(_ uuid: String) -> String {
    #"{"type":"user","uuid":"\#(uuid)","message":{"role":"user","content":"Fix the build"}}"#
  }

  private static func assistant(_ uuid: String) -> String {
    let message = #"{"id":"m-\#(uuid)","role":"assistant","content":[{"type":"text","text":"Looking."}]}"#
    return #"{"type":"assistant","uuid":"\#(uuid)","message":\#(message)}"#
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
