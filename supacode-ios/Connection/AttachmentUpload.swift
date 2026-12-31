import Foundation
import ImageIO
import SupacodeRemoteKit
import UniformTypeIdentifiers

/// Fork (remote upload): something picked for a message, before it is prepared.
enum AttachmentSource: Equatable, Sendable {
  /// A file this app can read (already copied out of any security scope).
  case file(URL)
  /// Bytes from the photo picker, the camera or the clipboard.
  case data(Data, name: String)
}

/// A file ready to send: a chip above the composer.
struct OutgoingAttachment: Equatable, Identifiable, Sendable {
  var id: UUID
  /// The name it gets on the Mac (`RemoteUpload.safeName`).
  var name: String
  var bytes: Int
  var isImage: Bool
  /// The prepared copy in the app's temporary folder.
  var url: URL
}

extension AttachmentClient {
  static var outgoingDirectory: URL {
    URL.temporaryDirectory.appending(path: "OutgoingAttachments", directoryHint: .isDirectory)
  }

  /// Copies of sent files, named as on the Mac, so the chat can draw a sent
  /// file's card (and open it) from the path the transcript echoes.
  static func sentDirectory(surfaceID: String) -> URL {
    URL.cachesDirectory
      .appending(path: "RemoteUploads", directoryHint: .isDirectory)
      .appending(path: surfaceID.uppercased(), directoryHint: .isDirectory)
  }

  /// This device's copy of a file it sent to `remotePath`, when it still has one.
  static func sentCopy(remotePath: String, surfaceID: String) -> URL? {
    let name = (remotePath as NSString).lastPathComponent
    guard !name.isEmpty else { return nil }
    let url = sentDirectory(surfaceID: surfaceID).appending(path: name, directoryHint: .notDirectory)
    return FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) ? url : nil
  }

  static func keepSentCopy(of attachment: OutgoingAttachment, remotePath: String, surfaceID: String) {
    let name = (remotePath as NSString).lastPathComponent
    guard !name.isEmpty else { return }
    let manager = FileManager.default
    let directory = sentDirectory(surfaceID: surfaceID)
    let destination = directory.appending(path: name, directoryHint: .notDirectory)
    try? manager.createDirectory(at: directory, withIntermediateDirectories: true)
    try? manager.removeItem(at: destination)
    try? manager.moveItem(at: attachment.url, to: destination)
  }

  static func tooLarge(_ name: String, bytes: Int) -> AttachmentError {
    .message("\(name) is \(bytes.formatted(.byteCount(style: .file))); the limit is 25 MB.")
  }

  /// Copies a picked file (file importer, drop, clipboard) into the temporary
  /// folder while its security scope is open. Refuses files over the cap
  /// before copying them.
  static func importCopy(of url: URL, suggestedName: String? = nil) throws -> URL {
    let scoped = url.startAccessingSecurityScopedResource()
    defer { if scoped { url.stopAccessingSecurityScopedResource() } }
    let manager = FileManager.default
    var name = url.lastPathComponent
    if let suggestedName, !suggestedName.isEmpty {
      // A drop's suggested name often lacks the extension its temporary file has.
      let ext = url.pathExtension
      name =
        (suggestedName as NSString).pathExtension.isEmpty && !ext.isEmpty ? "\(suggestedName).\(ext)" : suggestedName
    }
    let size = (try? manager.attributesOfItem(atPath: url.path(percentEncoded: false))[.size] as? Int) ?? 0
    guard size <= RemoteUpload.maxBytes else { throw tooLarge(name, bytes: size) }
    let directory = outgoingDirectory.appending(path: "import-\(UUID().uuidString)", directoryHint: .isDirectory)
    try manager.createDirectory(at: directory, withIntermediateDirectories: true)
    let destination = directory.appending(path: RemoteUpload.safeName(name), directoryHint: .notDirectory)
    try manager.copyItem(at: url, to: destination)
    return destination
  }

  /// Writes the file to send into `directory/<id>/`. An image that isn't
  /// already a small JPEG, PNG or GIF (HEIC, or anything over
  /// `RemoteUpload.photoMaxPixels`) becomes a scaled-down JPEG.
  static func prepareFile(_ source: AttachmentSource, into directory: URL, id: UUID) throws -> OutgoingAttachment {
    let manager = FileManager.default
    let folder = directory.appending(path: id.uuidString, directoryHint: .isDirectory)
    try manager.createDirectory(at: folder, withIntermediateDirectories: true)

    let original: Data
    var name: String
    switch source {
    case .file(let url):
      name = RemoteUpload.safeName(url.lastPathComponent)
      let size = (try? manager.attributesOfItem(atPath: url.path(percentEncoded: false))[.size] as? Int) ?? 0
      guard size <= RemoteUpload.maxBytes else { throw tooLarge(name, bytes: size) }
      original = try Data(contentsOf: url, options: .mappedIfSafe)
    case .data(let data, let dataName):
      name = RemoteUpload.safeName(dataName)
      original = data
    }

    var bytes = original
    var isImage = false
    if let image = CGImageSourceCreateWithData(original as CFData, nil),
      let identifier = CGImageSourceGetType(image) as String?,
      let type = UTType(identifier), type.conforms(to: .image), CGImageSourceGetCount(image) > 0
    {
      isImage = true
      if needsConversion(image, type: type), let jpeg = scaledJPEG(image) {
        bytes = jpeg
        name = ((name as NSString).deletingPathExtension as NSString).appendingPathExtension("jpg") ?? name
      }
    }
    guard bytes.count <= RemoteUpload.maxBytes else { throw tooLarge(name, bytes: bytes.count) }
    let destination = folder.appending(path: name, directoryHint: .notDirectory)
    try bytes.write(to: destination, options: .atomic)
    if case .file(let url) = source, url.deletingLastPathComponent().lastPathComponent.hasPrefix("import-") {
      // `importCopy`'s copy has served its purpose.
      try? manager.removeItem(at: url.deletingLastPathComponent())
    }
    return OutgoingAttachment(id: id, name: name, bytes: bytes.count, isImage: isImage, url: destination)
  }

  /// Formats Claude Code reads as they are, when the image is small enough.
  private static func needsConversion(_ image: CGImageSource, type: UTType) -> Bool {
    if type == .gif { return false }
    guard type == .jpeg || type == .png else { return true }
    let properties = CGImageSourceCopyPropertiesAtIndex(image, 0, nil) as? [CFString: Any]
    let width = properties?[kCGImagePropertyPixelWidth] as? Int ?? 0
    let height = properties?[kCGImagePropertyPixelHeight] as? Int ?? 0
    return max(width, height) > RemoteUpload.photoMaxPixels
  }

  /// A JPEG at most `RemoteUpload.photoMaxPixels` on its longest side, upright.
  private static func scaledJPEG(_ image: CGImageSource) -> Data? {
    let options: [CFString: Any] = [
      kCGImageSourceCreateThumbnailFromImageAlways: true,
      kCGImageSourceCreateThumbnailWithTransform: true,
      kCGImageSourceThumbnailMaxPixelSize: RemoteUpload.photoMaxPixels,
    ]
    guard let scaled = CGImageSourceCreateThumbnailAtIndex(image, 0, options as CFDictionary) else { return nil }
    let data = NSMutableData()
    guard
      let destination = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil)
    else { return nil }
    CGImageDestinationAddImage(
      destination, scaled, [kCGImageDestinationLossyCompressionQuality: 0.85] as CFDictionary)
    guard CGImageDestinationFinalize(destination) else { return nil }
    return data as Data
  }

  /// Sends the file in `RemoteUpload.chunkSize` pieces through `sendChunk`
  /// (which returns the command's output) and returns the path the Mac printed
  /// for the last one.
  static func uploadChunks(
    _ attachment: OutgoingAttachment,
    progress: @Sendable (Double) async -> Void,
    sendChunk: (_ offset: Int, _ total: Int, _ base64: String) async throws -> String
  ) async throws -> String {
    try await uploadChunks(
      Data(contentsOf: attachment.url, options: .mappedIfSafe), name: attachment.name, progress: progress,
      sendChunk: sendChunk)
  }

  static func uploadChunks(
    _ data: Data,
    name: String,
    progress: @Sendable (Double) async -> Void = { _ in },
    sendChunk: (_ offset: Int, _ total: Int, _ base64: String) async throws -> String
  ) async throws -> String {
    let total = data.count
    guard total <= RemoteUpload.maxBytes else { throw tooLarge(name, bytes: total) }
    var offset = 0
    var output = ""
    repeat {
      try Task.checkCancellation()
      let end = min(offset + RemoteUpload.chunkSize, total)
      let piece = data.subdata(in: offset..<end)
      output = try await sendChunk(offset, total, piece.base64EncodedString())
      offset = end
      await progress(total == 0 ? 1 : Double(offset) / Double(total))
    } while offset < total
    let path = output.trimmingCharacters(in: .whitespacesAndNewlines)
    guard path.hasPrefix("/") else {
      throw AttachmentError.message("The Mac didn't confirm \(name). Update Supacode on the Mac.")
    }
    return path
  }
}
