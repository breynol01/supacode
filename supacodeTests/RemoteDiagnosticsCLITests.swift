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

    let run = try await Self.cli(
      ["remote", "doctor", "--json"],
      [
        "HOME": home.path,
        "SUPACODE_REMOTE_LOGS_DIR": logs.path,
        // No app listens here, so the app check must fail rather than hang.
        "SUPACODE_SOCKET_PATH": home.appending(path: "no-socket").path,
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
        "SUPACODE_SOCKET_PATH": home.appending(path: "none").path,
      ])
    #expect(human.exitCode == 1)
    #expect(human.standardOutput.contains("✗ ~/.ssh:"))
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
