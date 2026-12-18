import Foundation

/// Fork (remote send): a file a process on the Mac sent to the phone with
/// `supacode remote send`, e.g. a screenshot an agent took because Benjamin
/// asked to see something while away from the Mac.
///
/// The CLI keeps each tab's outbox at
/// `~/.supacode/remote-outbox/<surface>/`: the files plus an `index.jsonl` of
/// these records, one per line. `supacode remote claude` returns the tab's
/// records as `ClaudeSessionResponse.attachments`; the phone reads the bytes in
/// chunks with `supacode remote outbox read`.
public struct RemoteAttachment: Codable, Equatable, Identifiable, Sendable {
  /// Mirrors the CLI's outbox directory, relative to the home directory.
  public static let directory = ".supacode/remote-outbox"
  public static let indexName = "index.jsonl"
  /// The CLI refuses larger files.
  public static let maxBytes = 25 * 1024 * 1024

  /// Which file of an attachment to read.
  public enum Variant: String, Codable, Sendable {
    /// The file as sent.
    case original
    /// A JPEG at most `previewMaxPixels` on its longest side, for images only.
    case preview
  }

  public static let previewMaxPixels = 1600

  public var id: String
  /// The sent file's name, as shown on the card.
  public var name: String
  public var caption: String?
  /// MIME type, e.g. `image/png` or `application/pdf`.
  public var mime: String
  public var bytes: Int
  /// ISO 8601 with fractional seconds, as Claude Code stamps transcript lines.
  public var createdAt: String
  /// Size of the preview JPEG; nil when there is none (not an image).
  public var previewBytes: Int?

  public init(
    id: String,
    name: String,
    caption: String? = nil,
    mime: String,
    bytes: Int,
    createdAt: String,
    previewBytes: Int? = nil
  ) {
    self.id = id
    self.name = name
    self.caption = caption
    self.mime = mime
    self.bytes = bytes
    self.createdAt = createdAt
    self.previewBytes = previewBytes
  }

  public var isImage: Bool { mime.hasPrefix("image/") }
  public var hasPreview: Bool { previewBytes != nil }
  public var date: Date? { Self.parseDate(createdAt) }

  /// Size of the file `variant` names, or nil when it doesn't exist.
  public func size(of variant: Variant) -> Int? {
    switch variant {
    case .original: bytes
    case .preview: previewBytes
    }
  }

  /// Parses Claude Code's transcript timestamps and `createdAt`, with or
  /// without fractional seconds.
  public static func parseDate(_ value: String) -> Date? {
    if let date = try? Date(value, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: true)) {
      return date
    }
    return try? Date(value, strategy: Date.ISO8601FormatStyle())
  }

  public static func formatDate(_ date: Date) -> String {
    date.formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true))
  }
}
