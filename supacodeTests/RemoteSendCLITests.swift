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

  // MARK: Helpers.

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
