import ArgumentParser
import Darwin
import Foundation
import ImageIO
import UniformTypeIdentifiers

// Fork (remote send): a process on the Mac (usually an agent) sends a file to
// the Supacode Remote chat of its tab. Everything is files on disk, like the
// published views (`remote view`); the app only sends the push.

extension RemoteCommand {
  struct Send: ParsableCommand {
    static let configuration = CommandConfiguration(
      commandName: "send",
      abstract: "Send a file (e.g. a screenshot) to Supacode Remote on your phone.",
      discussion: """
        The file shows up as a card in the tab's chat on the phone, with a push \
        when you're away from the Mac. Images get a preview the phone loads first. \
        Run it from inside a Supacode tab, or pass --surface. Files up to 25 MB.
        Example: screencapture -x -l <windowID> /tmp/shot.png && \
        supacode remote send /tmp/shot.png --caption "Grid editor"
        """
    )

    @Argument(help: "The file to send.")
    var file: String

    @Option(name: .long, help: "A line shown under the file on the phone.")
    var caption: String?

    @Option(name: .long, help: "Surface (content) UUID of the tab. Defaults to $SUPACODE_SURFACE_ID.")
    var surface: String?

    @OptionGroup var timeoutOption: TimeoutOption

    func run() throws {
      let environment = ProcessInfo.processInfo.environment
      guard let raw = surface ?? environment["SUPACODE_SURFACE_ID"], let surfaceID = UUID(uuidString: raw) else {
        throw ValidationError(
          "Not inside a Supacode tab: pass --surface <uuid> (the tab's surface ID).")
      }
      let source = URL(filePath: (file as NSString).expandingTildeInPath)
      let caption = caption?.trimmingCharacters(in: .whitespacesAndNewlines)
      let outbox = RemoteOutbox(environment: environment)
      let attachment = try outbox.send(
        source, caption: caption?.isEmpty == false ? caption : nil, surfaceID: surfaceID, now: Date())
      // Best effort: the file is already in the outbox, and the phone shows it
      // on its next poll whether or not the app pushes.
      _ = try? QueryDispatcher.commandQuery(
        resource: Query.attachmentSent,
        params: [
          Param.surfaceID: surfaceID.uuidString,
          Param.attachmentName: attachment[RemoteOutbox.Key.name] as? String ?? "",
          Param.attachmentMime: attachment[RemoteOutbox.Key.mime] as? String ?? "",
          Param.caption: caption ?? "",
        ],
        timeoutSeconds: min(timeoutOption.timeout, 5)
      )
      let data = try JSONSerialization.data(withJSONObject: attachment, options: [.sortedKeys])
      FileHandle.standardOutput.write(data)
      FileHandle.standardOutput.write(Data("\n".utf8))

      // Best effort: the send has succeeded whatever pruning runs into.
      var liveSurfaceIDs = Self.liveSurfaceIDs(timeoutSeconds: min(timeoutOption.timeout, 5))
      liveSurfaceIDs?.insert(surfaceID)
      let pruner = RemoteOutboxPruner(
        root: outbox.root, now: Date(), liveSurfaceIDs: liveSurfaceIDs,
        keepID: attachment[RemoteOutbox.Key.id] as? String ?? "")
      for problem in outbox.withIndexLock({ pruner.prune() }) {
        FileHandle.standardError.write(Data("Couldn't prune the send folder: \(problem)\n".utf8))
      }
    }

    /// The surfaces of the tabs open in the app; none when no app is running.
    /// Nil when the app is there but didn't answer. Never launches the app.
    static func liveSurfaceIDs(timeoutSeconds: Int) -> Set<UUID>? {
      if SocketDiscovery.fromEnvironment().map(SocketDiscovery.isAlive) != true {
        guard let sockets = try? SocketDiscovery.listAll() else { return nil }
        guard !sockets.isEmpty else { return [] }
      }
      guard let data = try? QueryDispatcher.rawQuery(resource: Query.snapshot, timeoutSeconds: timeoutSeconds),
        let snapshot = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
        let repositories = snapshot["repositories"] as? [[String: Any]]
      else { return nil }
      var surfaceIDs: Set<UUID> = []
      for repository in repositories {
        for worktree in repository["worktrees"] as? [[String: Any]] ?? [] {
          for tab in worktree["tabs"] as? [[String: Any]] ?? [] {
            guard let raw = tab[Param.surfaceID] as? String, let surfaceID = UUID(uuidString: raw) else { continue }
            surfaceIDs.insert(surfaceID)
          }
        }
      }
      return surfaceIDs
    }
  }

  struct Outbox: ParsableCommand {
    static let configuration = CommandConfiguration(
      abstract: "Read files sent with `supacode remote send` (used by the iOS app).",
      subcommands: [Read.self]
    )

    struct Read: ParsableCommand {
      static let configuration = CommandConfiguration(
        abstract: "Print a byte range of a sent file as base64.")

      @Option(name: .long, help: "Surface (content) UUID of the tab.")
      var surface: String

      @Option(name: .long, help: "Attachment ID.")
      var id: String

      @Option(name: .long, help: "original or preview.")
      var variant: RemoteOutbox.Variant = .original

      @Option(name: .long, help: "First byte to read.")
      var offset: Int = 0

      @Option(name: .long, help: "Bytes to read.")
      var length: Int = RemoteOutbox.maxReadLength

      func validate() throws {
        guard UUID(uuidString: surface) != nil else { throw ValidationError("--surface must be a UUID.") }
        guard RemoteOutbox.isSafeID(id) else { throw ValidationError("--id is not an attachment ID.") }
        guard offset >= 0 else { throw ValidationError("--offset must not be negative.") }
        guard (1...RemoteOutbox.maxReadLength).contains(length) else {
          throw ValidationError("--length must be 1...\(RemoteOutbox.maxReadLength).")
        }
      }

      func run() throws {
        let surfaceID = UUID(uuidString: surface) ?? UUID()
        let data = try RemoteOutbox().read(
          surfaceID: surfaceID, id: id, variant: variant, offset: offset, length: length)
        FileHandle.standardOutput.write(Data(data.base64EncodedString().utf8))
        FileHandle.standardOutput.write(Data("\n".utf8))
      }
    }
  }
}

/// `~/.supacode/remote-outbox/<SURFACE>/`: `<id>.original`, `<id>.preview` (images)
/// and `index.jsonl`, one `RemoteAttachment` JSON object per line, oldest first.
/// Mirrors `RemoteAttachment` in SupacodeRemoteKit by hand (the CLI links no
/// shared module). Overridable with `SUPACODE_REMOTE_OUTBOX_DIR`.
nonisolated struct RemoteOutbox {
  enum Variant: String, ExpressibleByArgument {
    case original
    case preview
  }

  /// `RemoteAttachment`'s JSON keys.
  enum Key {
    static let id = "id"
    static let name = "name"
    static let caption = "caption"
    static let mime = "mime"
    static let bytes = "bytes"
    static let createdAt = "createdAt"
    static let previewBytes = "previewBytes"
  }

  static let indexName = "index.jsonl"
  static let maxBytes = 25 * 1024 * 1024
  static let maxReadLength = 4 * 1024 * 1024
  static let previewMaxPixels = 1600

  let root: URL

  init(environment: [String: String] = ProcessInfo.processInfo.environment) {
    if let override = environment["SUPACODE_REMOTE_OUTBOX_DIR"], !override.isEmpty {
      root = URL(filePath: override, directoryHint: .isDirectory)
    } else {
      root = URL(filePath: RemoteDoctor.home(environment), directoryHint: .isDirectory)
        .appending(path: ".supacode/remote-outbox", directoryHint: .isDirectory)
    }
  }

  /// IDs this CLI makes: digits, lowercase hex and '-'.
  static func isSafeID(_ value: String) -> Bool {
    !value.isEmpty && value.count <= 64 && value.allSatisfy { $0.isNumber || ("a"..."f").contains($0) || $0 == "-" }
  }

  /// The surface's folder. Named after the canonical (uppercase) UUID, so the
  /// sender's `$SUPACODE_SURFACE_ID` and the phone's surface ID agree whatever
  /// case each uses.
  func folder(_ surfaceID: UUID) -> URL {
    root.appending(path: surfaceID.uuidString, directoryHint: .isDirectory)
  }

  // MARK: Send.

  /// Copies `source` into the outbox and records it; returns the record.
  func send(_ source: URL, caption: String?, surfaceID: UUID, now: Date) throws -> [String: Any] {
    let manager = FileManager.default
    var isDirectory: ObjCBool = false
    guard manager.fileExists(atPath: source.path(percentEncoded: false), isDirectory: &isDirectory),
      !isDirectory.boolValue
    else {
      throw ValidationError("No such file: \(source.path(percentEncoded: false))")
    }
    let size = (try? manager.attributesOfItem(atPath: source.path(percentEncoded: false))[.size] as? Int) ?? 0
    guard size <= Self.maxBytes else {
      throw ValidationError("The file is \(size.formatted(.byteCount(style: .file))); the limit is 25 MB.")
    }
    let folder = folder(surfaceID)
    try manager.createDirectory(at: folder, withIntermediateDirectories: true)
    let id = Self.makeID(now: now)
    try Self.copyAtomically(from: source, to: folder.appending(path: "\(id).original"))

    let mime = Self.mime(for: source)
    var record: [String: Any] = [
      Key.id: id,
      Key.name: source.lastPathComponent,
      Key.mime: mime,
      Key.bytes: size,
      Key.createdAt: now.formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true)),
    ]
    if let caption { record[Key.caption] = caption }
    if mime.hasPrefix("image/"), let preview = Self.preview(of: source) {
      let previewURL = folder.appending(path: "\(id).preview")
      try Self.writeAtomically(preview, to: previewURL)
      record[Key.previewBytes] = preview.count
    }
    try withIndexLock { try append(record, to: folder.appending(path: Self.indexName)) }
    return record
  }

  /// Held to append to an index and to prune, so a prune rewriting an index
  /// never loses the line a concurrent send appends. Unlocked if it can't lock.
  func withIndexLock<T>(_ body: () throws -> T) rethrows -> T {
    let descriptor = open(root.appending(path: ".lock").path(percentEncoded: false), O_RDWR | O_CREAT, 0o644)
    defer { if descriptor >= 0 { close(descriptor) } }
    if descriptor >= 0 { flock(descriptor, LOCK_EX) }
    return try body()
  }

  /// One whole line per write with O_APPEND, so a reader sees complete records.
  private func append(_ record: [String: Any], to index: URL) throws {
    var line = try JSONSerialization.data(withJSONObject: record, options: [.sortedKeys])
    line.append(0x0A)
    let descriptor = open(index.path(percentEncoded: false), O_WRONLY | O_APPEND | O_CREAT, 0o644)
    guard descriptor >= 0 else {
      throw ValidationError("Couldn't open the outbox index: \(String(cString: strerror(errno)))")
    }
    defer { close(descriptor) }
    let written = line.withUnsafeBytes { write(descriptor, $0.baseAddress, $0.count) }
    guard written == line.count else { throw ValidationError("Couldn't write the outbox index.") }
  }

  static func makeID(now: Date) -> String {
    let millis = Int(now.timeIntervalSince1970 * 1000)
    let random = UUID().uuidString.lowercased().replacing("-", with: "").prefix(8)
    return "\(millis)-\(random)"
  }

  static func mime(for url: URL) -> String {
    UTType(filenameExtension: url.pathExtension)?.preferredMIMEType ?? "application/octet-stream"
  }

  /// A JPEG at most `previewMaxPixels` on its longest side, or nil when ImageIO
  /// can't read the image.
  static func preview(of url: URL) -> Data? {
    guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
    let options: [CFString: Any] = [
      kCGImageSourceCreateThumbnailFromImageAlways: true,
      kCGImageSourceCreateThumbnailWithTransform: true,
      kCGImageSourceThumbnailMaxPixelSize: previewMaxPixels,
    ]
    guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
    let data = NSMutableData()
    guard
      let destination = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil)
    else { return nil }
    CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.8] as CFDictionary)
    guard CGImageDestinationFinalize(destination) else { return nil }
    return data as Data
  }

  private static func copyAtomically(from source: URL, to destination: URL) throws {
    let temporary = destination.appendingPathExtension("partial")
    try? FileManager.default.removeItem(at: temporary)
    try FileManager.default.copyItem(at: source, to: temporary)
    guard rename(temporary.path(percentEncoded: false), destination.path(percentEncoded: false)) == 0 else {
      throw ValidationError("Couldn't store the file: \(String(cString: strerror(errno)))")
    }
  }

  private static func writeAtomically(_ data: Data, to destination: URL) throws {
    try data.write(to: destination, options: .atomic)
  }

  // MARK: Read.

  /// The surface's records, oldest first. Malformed lines are skipped.
  func attachments(surfaceID: UUID) -> [[String: Any]] {
    let index = folder(surfaceID).appending(path: Self.indexName)
    guard let data = FileManager.default.contents(atPath: index.path(percentEncoded: false)) else { return [] }
    return data.split(separator: 0x0A).compactMap { line in
      guard let record = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any],
        let id = record[Key.id] as? String, Self.isSafeID(id)
      else { return nil }
      return record
    }
  }

  func read(surfaceID: UUID, id: String, variant: Variant, offset: Int, length: Int) throws -> Data {
    let url = folder(surfaceID).appending(path: "\(id).\(variant.rawValue)")
    guard let handle = try? FileHandle(forReadingFrom: url) else {
      throw ValidationError("That file is no longer on the Mac.")
    }
    defer { try? handle.close() }
    try handle.seek(toOffset: UInt64(offset))
    return try handle.read(upToCount: length) ?? Data()
  }
}
