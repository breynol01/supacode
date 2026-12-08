import Dependencies
import Foundation
import SupacodeRemoteKit

/// Fork (remote send): fetches files the Mac sent with `supacode remote send`.
///
/// Reads them in chunks with `supacode remote outbox read` over the same SSH
/// connection and keeps them in Caches, so each file crosses the network once.
struct AttachmentClient: Sendable {
  /// The local file for `variant` of `attachment`, downloading it when needed.
  var load:
    @Sendable (
      _ attachment: RemoteAttachment, _ variant: RemoteAttachment.Variant, _ surfaceID: String, HostConfig
    ) async throws -> URL
  /// Fork (remote upload): copies a picked item into the app's temporary
  /// folder ready to send; photos are scaled down and HEIC becomes JPEG.
  var prepare: @Sendable (_ source: AttachmentSource) async throws -> OutgoingAttachment
  /// Sends a prepared file to the tab's inbox on the Mac and returns its path
  /// there. `progress` gets the fraction sent after each chunk.
  var upload:
    @Sendable (
      _ attachment: OutgoingAttachment, _ surfaceID: String, HostConfig,
      _ progress: @Sendable (Double) async -> Void
    ) async throws -> String
}

extension AttachmentClient: DependencyKey {
  /// Raw bytes per command; about 2.7 MB of base64 on the wire.
  static let chunkSize = 2 * 1024 * 1024

  static let liveValue = AttachmentClient(
    load: { attachment, variant, surfaceID, host in
      @Dependency(\.remoteClient) var remoteClient
      return try await download(
        attachment, variant: variant, surfaceID: surfaceID,
        into: cacheDirectory(surfaceID: surfaceID)
      ) { offset, length in
        try await remoteClient.run(
          host.commands.outboxRead(
            surfaceID: surfaceID, id: attachment.id, variant: variant, offset: offset, length: length),
          host)
      }
    },
    prepare: { source in
      try prepareFile(source, into: outgoingDirectory, id: UUID())
    },
    upload: { attachment, surfaceID, host, progress in
      @Dependency(\.remoteClient) var remoteClient
      do {
        let path = try await uploadChunks(attachment, progress: progress) { offset, total, base64 in
          try await remoteClient.run(
            host.commands.upload(
              surfaceID: surfaceID, name: attachment.name, offset: offset, total: total, base64: base64),
            host)
        }
        keepSentCopy(of: attachment, remotePath: path, surfaceID: surfaceID)
        return path
      } catch {
        // Best effort: a refused chunk already removed the partial file, and
        // the Mac sweeps stale ones when the connection itself is gone.
        _ = try? await remoteClient.run(
          host.commands.uploadAbort(surfaceID: surfaceID, name: attachment.name), host)
        throw error
      }
    }
  )

  static let testValue = AttachmentClient(
    load: { _, _, _, _ in throw AttachmentError.message("No attachments in tests.") },
    prepare: { _ in throw AttachmentError.message("No attachments in tests.") },
    upload: { _, _, _, _ in throw AttachmentError.message("No attachments in tests.") }
  )

  enum AttachmentError: LocalizedError, Equatable {
    case message(String)
    var errorDescription: String? {
      switch self {
      case .message(let text): text
      }
    }
  }

  static func cacheDirectory(surfaceID: String) -> URL {
    URL.cachesDirectory
      .appending(path: "RemoteAttachments", directoryHint: .isDirectory)
      .appending(path: surfaceID.uppercased(), directoryHint: .isDirectory)
  }

  /// File name in the cache: the ID, the variant, and an extension Quick Look
  /// and the share sheet understand.
  static func fileName(_ attachment: RemoteAttachment, variant: RemoteAttachment.Variant) -> String {
    switch variant {
    case .preview:
      return "\(attachment.id).preview.jpg"
    case .original:
      let ext = (attachment.name as NSString).pathExtension
      let base = (attachment.name as NSString).deletingPathExtension
      // Keep the sent name, so a shared file is called what the Mac called it.
      let safe = String(base.map { $0.isLetter || $0.isNumber || "-_ .".contains($0) ? $0 : "_" }.prefix(80))
      return "\(attachment.id)/\(safe.isEmpty ? "file" : safe)\(ext.isEmpty ? "" : ".\(ext)")"
    }
  }

  /// Downloads in `chunkSize` pieces through `readChunk` (base64 text), then
  /// moves the finished file into place. A cached complete file is reused.
  static func download(
    _ attachment: RemoteAttachment,
    variant: RemoteAttachment.Variant,
    surfaceID: String,
    into directory: URL,
    readChunk: (_ offset: Int, _ length: Int) async throws -> String
  ) async throws -> URL {
    guard let total = attachment.size(of: variant) else {
      throw AttachmentError.message("This file has no preview.")
    }
    let destination = directory.appending(path: fileName(attachment, variant: variant))
    let manager = FileManager.default
    if let size = try? manager.attributesOfItem(atPath: destination.path(percentEncoded: false))[.size] as? Int,
      size == total
    {
      return destination
    }
    var data = Data(capacity: total)
    while data.count < total {
      let text = try await readChunk(data.count, min(chunkSize, total - data.count))
      guard let piece = Data(base64Encoded: text.trimmingCharacters(in: .whitespacesAndNewlines)), !piece.isEmpty
      else {
        throw AttachmentError.message("The Mac sent an unreadable piece of \(attachment.name).")
      }
      data.append(piece)
    }
    guard data.count == total else {
      throw AttachmentError.message("\(attachment.name) changed on the Mac while loading. Try again.")
    }
    try manager.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
    try data.write(to: destination, options: .atomic)
    return destination
  }
}

extension DependencyValues {
  var attachmentClient: AttachmentClient {
    get { self[AttachmentClient.self] }
    set { self[AttachmentClient.self] = newValue }
  }
}
