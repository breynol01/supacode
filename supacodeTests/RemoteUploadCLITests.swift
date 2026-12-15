import CryptoKit
import Foundation
import SupacodeRemoteKit
import Testing

@testable import supacode

/// Fork (remote upload): `supacode remote upload`, run as the bundled binary
/// against a temporary inbox, with the command lines the phone builds.
@Suite(.serialized)
struct RemoteUploadCLITests {
  private struct Run {
    let standardOutput: String
    let standardError: String
    let exitCode: Int32
  }

  @Test(.timeLimit(.minutes(2)))
  func chunkedUploadLandsByteForByteAndASecondCopyGetsItsOwnName() async throws {
    let inbox = try Self.temporaryDirectory()
    let surface = UUID()
    let original = Data((0..<300_000).map { UInt8(($0 * 7) % 251) })

    // The phone passes whatever case it holds; the folder is the canonical one.
    let first = try await Self.upload(
      original, name: "IMG 0042.pdf", chunk: 64 * 1024, surface: surface.uuidString.lowercased(), inbox)
    let folder = inbox.appending(path: surface.uuidString)
    #expect(first == folder.appending(path: "IMG_0042.pdf").path)
    let stored = try Data(contentsOf: URL(filePath: first))
    #expect(SHA256.hash(data: stored) == SHA256.hash(data: original))

    let second = try await Self.upload(
      original, name: "IMG 0042.pdf", chunk: 150_000, surface: surface.uuidString, inbox)
    #expect(second == folder.appending(path: "IMG_0042-2.pdf").path)
    #expect(try Data(contentsOf: URL(filePath: second)) == original)

    #expect(try Self.names(in: folder) == ["IMG_0042-2.pdf", "IMG_0042.pdf"])
  }

  @Test(.timeLimit(.minutes(2)))
  func aNameCannotLeaveTheInbox() async throws {
    let inbox = try Self.temporaryDirectory()
    let surface = UUID()
    let path = try await Self.upload(
      Data("hi".utf8), name: "../../.evil name.sh", chunk: 16, surface: surface.uuidString, inbox)
    #expect(path == inbox.appending(path: surface.uuidString).appending(path: "evil_name.sh").path)
  }

  @Test(.timeLimit(.minutes(2)))
  func refusedAndAbortedUploadsLeaveNothingBehind() async throws {
    let inbox = try Self.temporaryDirectory()
    let surface = UUID()
    let folder = inbox.appending(path: surface.uuidString)
    let builder = RemoteCommandBuilder(cliPath: "supacode")
    let chunk = Data(repeating: 7, count: 1000).base64EncodedString()

    // Over the 25 MB cap: refused before anything is created.
    let oversize = try await Self.cli(
      builder.upload(
        surfaceID: surface.uuidString, name: "big.bin", offset: 0, total: RemoteUpload.maxBytes + 1, base64: chunk),
      inbox)
    #expect(oversize.exitCode != 0)
    #expect(oversize.standardError.contains("25 MB"))
    #expect(!FileManager.default.fileExists(atPath: folder.path))

    // A chunk that doesn't start where the Mac's copy ends: refused, and the
    // partial file goes with it.
    let started = try await Self.cli(
      builder.upload(surfaceID: surface.uuidString, name: "a.bin", offset: 0, total: 3000, base64: chunk), inbox)
    #expect(started.exitCode == 0, "\(started.standardError)")
    #expect(started.standardOutput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    #expect(try Self.names(in: folder) == [".a.bin.partial"])
    let outOfStep = try await Self.cli(
      builder.upload(surfaceID: surface.uuidString, name: "a.bin", offset: 2000, total: 3000, base64: chunk), inbox)
    #expect(outOfStep.exitCode != 0)
    #expect(try Self.names(in: folder).isEmpty)

    // More bytes than announced.
    let overrun = try await Self.cli(
      builder.upload(surfaceID: surface.uuidString, name: "b.bin", offset: 0, total: 10, base64: chunk), inbox)
    #expect(overrun.exitCode != 0)
    #expect(try Self.names(in: folder).isEmpty)

    // The phone gave up halfway.
    let half = try await Self.cli(
      builder.upload(surfaceID: surface.uuidString, name: "c.bin", offset: 0, total: 3000, base64: chunk), inbox)
    #expect(half.exitCode == 0, "\(half.standardError)")
    let aborted = try await Self.cli(builder.uploadAbort(surfaceID: surface.uuidString, name: "c.bin"), inbox)
    #expect(aborted.exitCode == 0, "\(aborted.standardError)")
    #expect(try Self.names(in: folder).isEmpty)

    let notBase64 = try await Self.cli(
      builder.upload(surfaceID: surface.uuidString, name: "d.bin", offset: 0, total: 3, base64: "***"), inbox)
    #expect(notBase64.exitCode != 0)
    let badSurface = try await Self.cli(
      builder.upload(surfaceID: "nope", name: "d.bin", offset: 0, total: 1000, base64: chunk), inbox)
    #expect(badSurface.exitCode != 0)
    #expect(try Self.names(in: folder).isEmpty)
  }

  // MARK: Helpers.

  /// Uploads as the phone does; returns the path the last chunk printed.
  private static func upload(_ data: Data, name: String, chunk: Int, surface: String, _ inbox: URL) async throws
    -> String
  {
    let builder = RemoteCommandBuilder(cliPath: "supacode")
    var offset = 0
    var printed = ""
    repeat {
      let piece = data[offset..<min(offset + chunk, data.count)]
      let run = try await cli(
        builder.upload(
          surfaceID: surface, name: name, offset: offset, total: data.count, base64: piece.base64EncodedString()),
        inbox)
      #expect(run.exitCode == 0, "\(run.standardError)")
      offset += piece.count
      printed = run.standardOutput.trimmingCharacters(in: .whitespacesAndNewlines)
      // Only the last chunk prints the path.
      #expect(printed.isEmpty == (offset < data.count))
    } while offset < data.count
    return printed
  }

  private static func names(in folder: URL) throws -> [String] {
    try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted()
  }

  private static func temporaryDirectory() throws -> URL {
    let url = FileManager.default.temporaryDirectory.appending(path: "remote-upload-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url.resolvingSymlinksInPath()
  }

  /// Runs one of the builder's command lines through `sh`, as sshd would.
  private static func cli(_ line: String, _ inbox: URL) async throws -> Run {
    let executableURL = try #require(Bundle.main.resourceURL?.appending(path: "bin/supacode"))
    try #require(FileManager.default.fileExists(atPath: executableURL.path(percentEncoded: false)))
    let process = Process()
    let output = Pipe()
    let error = Pipe()
    process.executableURL = URL(filePath: "/bin/sh")
    // The builder quotes every word; swap its first (the CLI path) for the bundled binary.
    let arguments = line.dropFirst(RemoteCommandBuilder.quote("supacode").count)
    process.arguments = ["-c", RemoteCommandBuilder.quote(executableURL.path(percentEncoded: false)) + arguments]
    process.environment = ProcessInfo.processInfo.environment.merging(
      ["SUPACODE_REMOTE_INBOX_DIR": inbox.path]
    ) { _, override in override }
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
