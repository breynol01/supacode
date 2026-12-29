import Foundation
import SupacodeRemoteKit
import Testing

@testable import supacode

/// Fork (activity log): `supacode logs digest`, run as the bundled binary over
/// fixture files from the Mac and one device.
@Suite(.serialized)
struct LogsDigestCLITests {
  @Test(.timeLimit(.minutes(2)))
  func digestMergesMacAndDeviceEventsAndReports() async throws {
    let root = FileManager.default.temporaryDirectory.appending(path: "logs-digest-\(UUID().uuidString)")
    let mac = root.appending(path: "mac")
    let devices = root.appending(path: "devices")
    let phone = devices.appending(path: "iPhone-TEST01")
    for directory in [mac, phone] {
      try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }
    let now = Date()
    let macWriter = ActivityLogWriter(directory: mac, source: "mac")
    macWriter.record(
      .log(.error, category: "Git", message: "fetch failed for /tmp/repo", source: "mac", timestamp: now - 60))
    macWriter.record(ActivityEvent(timestamp: now - 120, source: "mac", event: "worktree_created", outcome: .ok))
    macWriter.flush()
    // A device file, as the phone ships it: its source says "ios".
    let phoneWriter = ActivityLogWriter(directory: phone, source: "ios")
    for second in 0..<4 {
      phoneWriter.record(ActivityEvent(timestamp: now - 300 + Double(second), source: "ios", event: "chat_send"))
    }
    phoneWriter.flush()
    let stamp = (now - 600).formatted(.iso8601).replacing(":", with: "")
    try Data("x".utf8).write(to: phone.appending(path: "unclean-exit-\(stamp)-AB12.txt"))

    let run = try await Self.cli(
      ["logs", "digest", "--since", "1h"],
      ["SUPACODE_ACTIVITY_LOG_DIR": mac.path, "SUPACODE_REMOTE_LOGS_DIR": devices.path])

    #expect(run.exitCode == 0, "\(run.standardError)")
    let output = run.standardOutput
    #expect(output.contains("- 6 events from iPhone-TEST01, mac"))
    #expect(output.contains("NEW error ×1 [sig:"))
    #expect(output.contains("[Git] fetch failed for <path> (mac;"))
    #expect(output.contains("- unclean-exit ×1 on iPhone-TEST01, latest"))
    #expect(output.contains("- chat_send ×4 within 30 s on iPhone-TEST01"))

    let bad = try await Self.cli(["logs", "digest", "--since", "yesterday"], [:])
    #expect(bad.exitCode != 0)
  }

  private struct Run {
    let standardOutput: String
    let standardError: String
    let exitCode: Int32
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
