import CoreGraphics
import Foundation
import ImageIO
import SupacodeRemoteKit
import Testing
import UniformTypeIdentifiers

@testable import supacode

/// Fork (remote send): `supacode remote send`, `remote outbox read` and the
/// `attachments` in `remote claude`, run as the bundled binary against a
/// temporary outbox and no app socket.
@Suite(.serialized)
struct RemoteSendCLITests {
  private struct Run {
    let standardOutput: String
    let standardError: String
    let exitCode: Int32
  }

  @Test(.timeLimit(.minutes(2)))
  func sentImageAndPDFReadBackByteForByteWhateverTheSurfaceCase() async throws {
    let outbox = try Self.temporaryDirectory()
    let files = try Self.temporaryDirectory()
    let surface = UUID()
    let environment = Self.environment(outbox: outbox, surface: surface.uuidString.lowercased())

    let png = files.appending(path: "grid.png")
    try Self.writePNG(width: 3200, height: 1200, to: png)
    let sentImage = try await Self.cli(["remote", "send", png.path, "--caption", "Tape Color grid"], environment)
    #expect(sentImage.exitCode == 0, "\(sentImage.standardError)")
    let image = try JSONDecoder().decode(RemoteAttachment.self, from: Data(sentImage.standardOutput.utf8))
    #expect(image.name == "grid.png")
    #expect(image.mime == "image/png")
    #expect(image.caption == "Tape Color grid")
    #expect(image.bytes == (try Data(contentsOf: png)).count)
    let previewBytes = try #require(image.previewBytes)

    let pdf = files.appending(path: "spec.pdf")
    let pdfData = Data((0..<300_000).map { UInt8($0 % 251) })
    try pdfData.write(to: pdf)
    // Passing --surface in upper case lands in the same folder.
    let sentPDF = try await Self.cli(
      ["remote", "send", pdf.path, "--surface", surface.uuidString.uppercased()], environment)
    #expect(sentPDF.exitCode == 0, "\(sentPDF.standardError)")
    let document = try JSONDecoder().decode(RemoteAttachment.self, from: Data(sentPDF.standardOutput.utf8))
    #expect(document.mime == "application/pdf")
    #expect(document.previewBytes == nil)

    // `remote claude` lists both, oldest first, for either case of the surface.
    let session = try await Self.cli(["remote", "claude", "--surface", surface.uuidString.uppercased()], environment)
    let response = try JSONDecoder().decode(ClaudeSessionResponse.self, from: Data(session.standardOutput.utf8))
    #expect(response.attachments?.map(\.id) == [image.id, document.id])

    // Chunked reads (as the phone does) reassemble the original exactly.
    let readPDF = try await Self.read(document, variant: .original, chunk: 32 * 1024, surface: surface, environment)
    #expect(readPDF == pdfData)
    let readPNG = try await Self.read(image, variant: .original, chunk: 32 * 1024, surface: surface, environment)
    #expect(readPNG == (try Data(contentsOf: png)))

    let preview = try await Self.read(image, variant: .preview, chunk: 4 * 1024 * 1024, surface: surface, environment)
    #expect(preview.count == previewBytes)
    let source = try #require(CGImageSourceCreateWithData(preview as CFData, nil))
    let properties = try #require(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
    #expect(properties[kCGImagePropertyPixelWidth] as? Int == RemoteAttachment.previewMaxPixels)
  }

  @Test(.timeLimit(.minutes(2)))
  func refusesMissingSurfaceOversizeFilesAndBadIDs() async throws {
    let outbox = try Self.temporaryDirectory()
    let files = try Self.temporaryDirectory()
    let small = files.appending(path: "a.txt")
    try Data("hi".utf8).write(to: small)

    let noSurface = try await Self.cli(["remote", "send", small.path], Self.environment(outbox: outbox, surface: ""))
    #expect(noSurface.exitCode != 0)
    #expect(noSurface.standardError.contains("--surface"))

    let surface = UUID()
    let environment = Self.environment(outbox: outbox, surface: surface.uuidString)
    let big = files.appending(path: "big.bin")
    FileManager.default.createFile(atPath: big.path, contents: nil)
    let handle = try FileHandle(forWritingTo: big)
    try handle.truncate(atOffset: UInt64(RemoteAttachment.maxBytes + 1))
    try handle.close()
    let oversize = try await Self.cli(["remote", "send", big.path], environment)
    #expect(oversize.exitCode != 0)
    #expect(!FileManager.default.fileExists(atPath: outbox.appending(path: surface.uuidString).path))

    let missing = try await Self.cli(["remote", "send", files.appending(path: "nope.png").path], environment)
    #expect(missing.exitCode != 0)

    for id in ["../index", "ABC", "a/b", ""] {
      let rejected = try await Self.cli(
        ["remote", "outbox", "read", "--surface", surface.uuidString, "--id", id], environment)
      #expect(rejected.exitCode != 0, "accepted \(id)")
    }
  }

  @Test(.timeLimit(.minutes(2)))
  func sendPrunesOrphanFoldersAndOldRecords() async throws {
    let outbox = try Self.temporaryDirectory()
    let files = try Self.temporaryDirectory()
    let surface = UUID()
    let environment = Self.environment(outbox: outbox, surface: surface.uuidString)
    let now = Date()

    // Closed tabs: one idle for 8 days, one that sent 2 days ago.
    let staleOrphan = UUID()
    let staleID = try Self.seed(outbox, staleOrphan, age: Self.days(8), now: now)
    let recentOrphan = UUID()
    let recentID = try Self.seed(outbox, recentOrphan, age: Self.days(2), now: now)
    // The sending tab: one record past 30 days, one inside, one malformed line.
    let expiredID = try Self.seed(outbox, surface, age: Self.days(31), now: now)
    let keptID = try Self.seed(outbox, surface, age: Self.days(29), now: now)
    let index = outbox.appending(path: "\(surface.uuidString)/\(RemoteAttachment.indexName)")
    try Data((try String(contentsOf: index, encoding: .utf8) + "not json\n").utf8).write(to: index)

    let file = files.appending(path: "a.txt")
    try Data("hi".utf8).write(to: file)
    let sent = try await Self.cli(["remote", "send", file.path], environment)
    #expect(sent.exitCode == 0, "\(sent.standardError)")
    let attachment = try JSONDecoder().decode(RemoteAttachment.self, from: Data(sent.standardOutput.utf8))

    let manager = FileManager.default
    #expect(!manager.fileExists(atPath: outbox.appending(path: staleOrphan.uuidString).path))
    #expect(Self.ids(outbox, recentOrphan) == [recentID])
    #expect(manager.fileExists(atPath: outbox.appending(path: "\(recentOrphan.uuidString)/\(recentID).original").path))

    let folder = outbox.appending(path: surface.uuidString)
    #expect(Self.ids(outbox, surface) == [keptID, attachment.id])
    #expect(try String(contentsOf: index, encoding: .utf8).contains("not json\n"))
    #expect(!manager.fileExists(atPath: folder.appending(path: "\(expiredID).original").path))
    #expect(!manager.fileExists(atPath: folder.appending(path: "\(expiredID).preview").path))
    #expect(manager.fileExists(atPath: folder.appending(path: "\(keptID).original").path))
    #expect(manager.fileExists(atPath: folder.appending(path: "\(keptID).preview").path))
    // Only the index and the surviving files: no temporary file is left behind.
    #expect(
      Set(try manager.contentsOfDirectory(atPath: folder.path)) == [
        RemoteAttachment.indexName, "\(keptID).original", "\(keptID).preview", "\(attachment.id).original",
      ])

    for id in [expiredID, staleID] {
      let owner = id == expiredID ? surface : staleOrphan
      let gone = try await Self.cli(
        ["remote", "outbox", "read", "--surface", owner.uuidString, "--id", id], environment)
      #expect(gone.exitCode != 0)
      #expect(gone.standardError.contains("That file is no longer on the Mac."))
    }
  }

  @Test(.timeLimit(.minutes(2)))
  func sendCapsTheOutboxOldestFirst() async throws {
    let outbox = try Self.temporaryDirectory()
    let files = try Self.temporaryDirectory()
    let surface = UUID()
    let other = UUID()
    let environment = Self.environment(outbox: outbox, surface: surface.uuidString)
    let now = Date()
    let megabyte = 1024 * 1024

    // 600 MB of recent files across two tabs (sparse, so the test stays cheap).
    let oldest = try Self.seed(outbox, other, age: Self.days(3), now: now, bytes: 200 * megabyte)
    let middle = try Self.seed(outbox, surface, age: Self.days(2), now: now, bytes: 200 * megabyte)
    let newest = try Self.seed(outbox, other, age: Self.days(1), now: now, bytes: 200 * megabyte)

    let file = files.appending(path: "a.txt")
    try Data("hi".utf8).write(to: file)
    let sent = try await Self.cli(["remote", "send", file.path], environment)
    #expect(sent.exitCode == 0, "\(sent.standardError)")
    let attachment = try JSONDecoder().decode(RemoteAttachment.self, from: Data(sent.standardOutput.utf8))

    #expect(Self.ids(outbox, other) == [newest])
    #expect(Self.ids(outbox, surface) == [middle, attachment.id])
    let dropped = outbox.appending(path: "\(other.uuidString)/\(oldest).original")
    #expect(!FileManager.default.fileExists(atPath: dropped.path))
    #expect(try Self.totalBytes(outbox) <= 500 * megabyte)
  }

  @Test(.timeLimit(.minutes(2)))
  func sendSucceedsWhenPruningFails() async throws {
    let outbox = try Self.temporaryDirectory()
    let files = try Self.temporaryDirectory()
    let surface = UUID()
    let environment = Self.environment(outbox: outbox, surface: surface.uuidString)
    let now = Date()
    let manager = FileManager.default

    // A folder that can't be listed, and one whose index isn't a file.
    let unreadable = outbox.appending(path: UUID().uuidString)
    try manager.createDirectory(at: unreadable, withIntermediateDirectories: true)
    try manager.setAttributes([.posixPermissions: 0o000], ofItemAtPath: unreadable.path)
    defer { try? manager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: unreadable.path) }
    let broken = outbox.appending(path: UUID().uuidString)
    try manager.createDirectory(
      at: broken.appending(path: RemoteAttachment.indexName), withIntermediateDirectories: true)
    // Pruning still does the rest of its work.
    let expiredID = try Self.seed(outbox, surface, age: Self.days(31), now: now)

    let file = files.appending(path: "a.txt")
    try Data("hi".utf8).write(to: file)
    let sent = try await Self.cli(["remote", "send", file.path], environment)
    #expect(sent.exitCode == 0, "\(sent.standardError)")
    let attachment = try JSONDecoder().decode(RemoteAttachment.self, from: Data(sent.standardOutput.utf8))
    #expect(Self.ids(outbox, surface) == [attachment.id])
    #expect(!manager.fileExists(atPath: outbox.appending(path: "\(surface.uuidString)/\(expiredID).original").path))
    #expect(manager.fileExists(atPath: unreadable.path))
    #expect(manager.fileExists(atPath: broken.path))

    let read = try await Self.read(attachment, variant: .original, chunk: 1024, surface: surface, environment)
    #expect(read == Data("hi".utf8))
  }

  // MARK: Helpers.

  private static func days(_ count: Double) -> TimeInterval { count * 24 * 60 * 60 }

  /// Writes a record as a send `age` ago would have left it: the files, the
  /// index line and their modification dates. Returns the record's ID.
  private static func seed(
    _ outbox: URL, _ surface: UUID, age: TimeInterval, now: Date, bytes: Int = 4
  ) throws -> String {
    let manager = FileManager.default
    let folder = outbox.appending(path: surface.uuidString)
    try manager.createDirectory(at: folder, withIntermediateDirectories: true)
    let date = now.addingTimeInterval(-age)
    let id = "\(Int(date.timeIntervalSince1970 * 1000))-\(UUID().uuidString.lowercased().prefix(8))"
    let record = RemoteAttachment(
      id: id, name: "old.png", mime: "image/png", bytes: bytes,
      createdAt: date.formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true)), previewBytes: 4)
    let index = folder.appending(path: RemoteAttachment.indexName)
    var lines = manager.contents(atPath: index.path) ?? Data()
    lines.append(try JSONEncoder().encode(record))
    lines.append(0x0A)
    try lines.write(to: index)
    let original = folder.appending(path: "\(id).original")
    #expect(manager.createFile(atPath: original.path, contents: nil))
    let handle = try FileHandle(forWritingTo: original)
    try handle.truncate(atOffset: UInt64(bytes))
    try handle.close()
    let preview = folder.appending(path: "\(id).preview")
    try Data("prev".utf8).write(to: preview)
    for url in [index, original, preview] {
      try manager.setAttributes([.modificationDate: date], ofItemAtPath: url.path)
    }
    return id
  }

  /// The IDs in a surface's index, in order; malformed lines are skipped.
  private static func ids(_ outbox: URL, _ surface: UUID) -> [String] {
    let index = outbox.appending(path: "\(surface.uuidString)/\(RemoteAttachment.indexName)")
    guard let data = FileManager.default.contents(atPath: index.path) else { return [] }
    return data.split(separator: 0x0A).compactMap {
      (try? JSONDecoder().decode(RemoteAttachment.self, from: Data($0)))?.id
    }
  }

  private static func totalBytes(_ outbox: URL) throws -> Int {
    let manager = FileManager.default
    return try manager.subpathsOfDirectory(atPath: outbox.path).reduce(0) { total, path in
      let attributes = try manager.attributesOfItem(atPath: outbox.appending(path: path).path)
      return attributes[.type] as? FileAttributeType == .typeRegular ? total + (attributes[.size] as? Int ?? 0) : total
    }
  }

  private static func read(
    _ attachment: RemoteAttachment,
    variant: RemoteAttachment.Variant,
    chunk: Int,
    surface: UUID,
    _ environment: [String: String]
  ) async throws -> Data {
    let total = try #require(attachment.size(of: variant))
    let builder = RemoteCommandBuilder(cliPath: "supacode")
    var data = Data()
    while data.count < total {
      let line = builder.outboxRead(
        surfaceID: surface.uuidString, id: attachment.id, variant: variant, offset: data.count, length: chunk)
      // The builder's quoted words, unquoted, minus the CLI path.
      let arguments = line.split(separator: " ").dropFirst().map { String($0.dropFirst().dropLast()) }
      let run = try await cli(arguments, environment)
      #expect(run.exitCode == 0, "\(run.standardError)")
      let piece = try #require(Data(base64Encoded: run.standardOutput.trimmingCharacters(in: .whitespacesAndNewlines)))
      #expect(!piece.isEmpty)
      data.append(piece)
    }
    return data
  }

  private static func environment(outbox: URL, surface: String) -> [String: String] {
    [
      "SUPACODE_REMOTE_OUTBOX_DIR": outbox.path,
      "SUPACODE_SURFACE_ID": surface,
      // No app to push through: the send must still succeed.
      "SUPACODE_SOCKET_PATH": "/tmp/supacode-remote-send-tests-\(UUID().uuidString).sock",
      // ...and none to ask for open tabs, even when a real Supacode is running
      // beside the test host: pruning then treats every other folder as closed.
      "SUPACODE_SOCKET_DIR": "/tmp/supacode-remote-send-tests-\(UUID().uuidString)",
    ]
  }

  private static func writePNG(width: Int, height: Int, to url: URL) throws {
    let context = try #require(
      CGContext(
        data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    context.setFillColor(CGColor(red: 0.2, green: 0.5, blue: 0.8, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: width / 2, height: height))
    let image = try #require(context.makeImage())
    let destination = try #require(
      CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil))
    CGImageDestinationAddImage(destination, image, nil)
    #expect(CGImageDestinationFinalize(destination))
  }

  private static func temporaryDirectory() throws -> URL {
    let url = FileManager.default.temporaryDirectory.appending(path: "remote-send-\(UUID().uuidString)")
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
