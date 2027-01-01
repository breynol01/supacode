import Foundation
import SupacodeRemoteKit
import Testing

@testable import supacode

/// Fork (remote companion): `supacode remote diagnostics` and `remote doctor`,
/// run as the bundled binary with a fake home and logs folder.
@Suite(.serialized)
struct RemoteDiagnosticsCLITests {
  private struct Run {
    let standardOutput: String
    let standardError: String
    let exitCode: Int32
  }

  @Test(.timeLimit(.minutes(2)))
  func uploadWritesChunksAndRejectsPathTricks() async throws {
    let logs = try Self.temporaryDirectory()
    let builder = RemoteCommandBuilder(cliPath: "supacode")
    #expect(
      builder.diagnosticsUpload(device: "iPhone-1", name: "a.json", base64: "eyJ9", append: true)
        == "'supacode' 'remote' 'diagnostics' 'upload' '--device' 'iPhone-1' '--name' 'a.json'"
        + " '--data' 'eyJ9' '--append'"
    )

    let environment = ["SUPACODE_REMOTE_LOGS_DIR": logs.path]
    let first = try await Self.cli(
      [
        "remote", "diagnostics", "upload", "--device", "iPhone-1", "--name", "crash-1.json", "--data",
        Self.b64("{\"a\":"),
      ],
      environment)
    #expect(first.exitCode == 0, "\(first.standardError)")
    let second = try await Self.cli(
      [
        "remote", "diagnostics", "upload", "--device", "iPhone-1", "--name", "crash-1.json", "--data", Self.b64("1}"),
        "--append",
      ], environment)
    #expect(second.exitCode == 0, "\(second.standardError)")
    let written = try String(contentsOf: logs.appending(path: "iPhone-1/crash-1.json"), encoding: .utf8)
    #expect(written == "{\"a\":1}")

    let escapee = "escaped-\(UUID().uuidString)"
    for (device, name) in [
      ("../escape", escapee), ("iPhone", "../\(escapee)"), (".hidden", escapee), ("iPhone", "a b"),
    ] {
      let rejected = try await Self.cli(
        ["remote", "diagnostics", "upload", "--device", device, "--name", name, "--data", "AA=="], environment)
      #expect(rejected.exitCode != 0, "accepted \(device)/\(name)")
    }
    #expect(!FileManager.default.fileExists(atPath: logs.deletingLastPathComponent().appending(path: escapee).path))
  }

  @Test(.timeLimit(.minutes(2)))
  func doctorFlagsWritableFoldersMissingKeysAndADeadAppAsJSON() async throws {
    let home = try Self.temporaryDirectory()
    let logs = try Self.temporaryDirectory()
    let ssh = home.appending(path: ".ssh")
    try FileManager.default.createDirectory(at: ssh, withIntermediateDirectories: true)
    try FileManager.default.setAttributes([.posixPermissions: 0o777], ofItemAtPath: ssh.path)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: home.path)
    try Data("crash".utf8).write(
      to: try Self.makeDirectory(logs.appending(path: "iPhone-1")).appending(path: "crash-x.json"))

    // The only instance around accepts no connections, so the app check must
    // fail rather than reach the test host (or a real app) or launch one.
    let sockets = try Self.makeDirectory(home.appending(path: "sockets"))
    let deadApp = try Self.foreignProcess()
    defer { deadApp.terminate() }
    try Data().write(to: sockets.appending(path: "pid-\(deadApp.processIdentifier)"))

    let run = try await Self.cli(
      ["remote", "doctor", "--json"],
      [
        "HOME": home.path,
        "SUPACODE_REMOTE_LOGS_DIR": logs.path,
        "SUPACODE_SOCKET_DIR": sockets.path, "SUPACODE_SOCKET_PATH": home.appending(path: "no-socket").path,
      ])
    // JSON mode always exits 0 so the phone can read the statuses.
    #expect(run.exitCode == 0, "\(run.standardError)")
    let report = try JSONDecoder().decode(RemoteDoctorReport.self, from: Data(run.standardOutput.utf8))
    let status = Dictionary(uniqueKeysWithValues: report.checks.map { ($0.id, $0.status) })
    #expect(status["home-permissions"] == .pass)
    #expect(status["ssh-permissions"] == .fail)
    #expect(status["device-keys"] == .fail)
    #expect(status["app"] == .fail)
    #expect(status["phone-diagnostics"] == .warn)
    #expect(report.checks.first { $0.id == "ssh-permissions" }?.hint == "chmod 700 \(ssh.path)")

    let human = try await Self.cli(
      ["remote", "doctor"],
      [
        "HOME": home.path, "SUPACODE_REMOTE_LOGS_DIR": logs.path,
        "SUPACODE_SOCKET_DIR": sockets.path, "SUPACODE_SOCKET_PATH": home.appending(path: "none").path,
      ])
    #expect(human.exitCode == 1)
    #expect(human.standardOutput.contains("✗ ~/.ssh:"))
  }

  // MARK: Fork (remote hardening).

  /// An app that accepts the socket and never answers: the CLI says so and
  /// exits 75, and the phone's read commands never wait the 180 s default.
  @Test(.timeLimit(.minutes(1)))
  func silentAppExits75() async throws {
    // `SocketDiscovery.isAlive` wants `pid-<live pid>`: the test runner's own.
    let directory = try Self.makeDirectory(URL(filePath: "/tmp/sc-\(UUID().uuidString.prefix(8))"))
    let path = directory.appending(path: "pid-\(getpid())").path
    let listener = try Self.silentListener(path: path)
    defer {
      close(listener)
      try? FileManager.default.removeItem(at: directory)
    }
    let run = try await Self.cli(
      ["remote", "snapshot", "--timeout", "1"], ["SUPACODE_SOCKET_PATH": path])
    #expect(run.exitCode == 75, "\(run.standardError)")
    #expect(run.standardError.contains("Supacode app did not answer within 6 s."))
  }

  // MARK: Fork (remote companion), #84.

  /// The installed app, a dev build and a stale socket: the CLI picks the
  /// instance in its own app bundle (here the test host) instead of refusing.
  @Test(.timeLimit(.minutes(1)))
  func sameBundleInstanceWinsOverAnotherLiveInstance() async throws {
    let directory = try Self.makeDirectory(URL(filePath: "/tmp/sc-\(UUID().uuidString.prefix(8))"))
    let listener = try Self.silentListener(path: directory.appending(path: "pid-\(getpid())").path)
    let foreign = try Self.foreignProcess()
    let dead = try Self.foreignProcess()
    dead.terminate()
    dead.waitUntilExit()
    defer {
      close(listener)
      foreign.terminate()
      try? FileManager.default.removeItem(at: directory)
    }
    for pid in [foreign.processIdentifier, dead.processIdentifier] {
      try Data().write(to: directory.appending(path: "pid-\(pid)"))
    }
    let run = try await Self.cli(
      ["remote", "snapshot", "--timeout", "1"],
      ["SUPACODE_SOCKET_DIR": directory.path, "SUPACODE_SOCKET_PATH": directory.appending(path: "none").path])
    #expect(!run.standardError.contains("Multiple Supacode instances found"), "\(run.standardError)")
    #expect(run.exitCode == 75, "\(run.standardError)")
    #expect(run.standardError.contains("Supacode app did not answer"))
  }

  @Test(.timeLimit(.minutes(1)))
  func instancesOutsideTheBundleStayAmbiguous() async throws {
    let directory = try Self.makeDirectory(URL(filePath: "/tmp/sc-\(UUID().uuidString.prefix(8))"))
    let foreign = [try Self.foreignProcess(), try Self.foreignProcess()]
    defer {
      foreign.forEach { $0.terminate() }
      try? FileManager.default.removeItem(at: directory)
    }
    for process in foreign {
      try Data().write(to: directory.appending(path: "pid-\(process.processIdentifier)"))
    }
    let run = try await Self.cli(
      ["remote", "snapshot", "--timeout", "1"],
      ["SUPACODE_SOCKET_DIR": directory.path, "SUPACODE_SOCKET_PATH": directory.appending(path: "none").path])
    #expect(run.exitCode != 0)
    #expect(run.standardError.contains("Multiple Supacode instances found"), "\(run.standardError)")
  }

  /// A live process whose executable is outside the app bundle.
  private static func foreignProcess() throws -> Process {
    let process = Process()
    process.executableURL = URL(filePath: "/bin/sleep")
    process.arguments = ["60"]
    try process.run()
    return process
  }

  @Test func phoneReadsCarryABoundedTimeout() {
    let builder = RemoteCommandBuilder(cliPath: "supacode")
    let bounded = "'--timeout' '\(RemoteCommandBuilder.boundedTimeoutSeconds)'"
    let commands = [
      builder.snapshot(),
      builder.claudeSession(surfaceID: "S", since: 3),
      builder.claudeFollow(surfaceID: "S", since: nil),
      builder.claudeInput(surfaceID: "S", text: "hi"),
      builder.claudeKey(surfaceID: "S", key: .enter),
      builder.registerDevice(token: "abcd", environment: .production, name: "iPhone"),
    ]
    for command in commands {
      #expect(command.contains(bounded), "\(command)")
    }
    #expect(RemoteCommandBuilder.boundedTimeoutSeconds <= 15)
  }

  /// Binds and listens but never accepts: connects succeed from the backlog,
  /// reads never see a byte.
  private static func silentListener(path: String) throws -> Int32 {
    let socketFD = socket(AF_UNIX, SOCK_STREAM, 0)
    try #require(socketFD >= 0)
    var addr = sockaddr_un()
    addr.sun_family = sa_family_t(AF_UNIX)
    let bytes = path.utf8CString
    _ = withUnsafeMutablePointer(to: &addr.sun_path) { sunPath in
      bytes.withUnsafeBufferPointer { memcpy(sunPath, $0.baseAddress!, $0.count) }
    }
    let length = socklen_t(MemoryLayout<sa_family_t>.size + bytes.count)
    let bound = withUnsafePointer(to: &addr) {
      $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(socketFD, $0, length) }
    }
    try #require(bound == 0)
    try #require(listen(socketFD, 8) == 0)
    return socketFD
  }

  // MARK: Helpers.

  private static func b64(_ text: String) -> String { Data(text.utf8).base64EncodedString() }

  private static func temporaryDirectory() throws -> URL {
    try makeDirectory(FileManager.default.temporaryDirectory.appending(path: "remote-diag-\(UUID().uuidString)"))
  }

  private static func makeDirectory(_ url: URL) throws -> URL {
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
  }

  private static func cli(_ arguments: [String], _ environment: [String: String]) async throws -> Run {
    let executableURL = try #require(Bundle.main.resourceURL?.appending(path: "bin/supacode"))
    try #require(FileManager.default.fileExists(atPath: executableURL.path(percentEncoded: false)))
    let process = Process()
    let output = Pipe()
    let error = Pipe()
    process.executableURL = executableURL
    process.arguments = arguments
    process.environment = ProcessInfo.processInfo.environment.merging(environment) { _, override in override }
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
