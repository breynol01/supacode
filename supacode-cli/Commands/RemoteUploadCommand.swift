import ArgumentParser
import Darwin
import Foundation

// Fork (remote upload): the phone sends a file to the Mac, the reverse of
// `remote outbox read`. The file lands in the tab's inbox and the phone puts
// the printed path into the prompt it types, so Claude Code reads it like a
// file dragged into the terminal.

extension RemoteCommand {
  struct Upload: ParsableCommand {
    static let configuration = CommandConfiguration(
      commandName: "upload",
      abstract: "Write one base64 chunk of a file sent from Supacode Remote (used by the iOS app).",
      discussion: """
        Chunks arrive in order, the first at --offset 0. The file is built in a \
        hidden partial file and renamed into ~/.supacode/remote-inbox/<SURFACE>/ \
        when the last chunk lands; that call prints the final path. Any refused \
        chunk removes the partial file. Files up to 25 MB.
        """
    )

    @Option(name: .long, help: "Surface (content) UUID of the tab.")
    var surface: String

    @Option(name: .long, help: "File name.")
    var name: String

    @Option(name: .long, help: "Where this chunk starts in the file.")
    var offset: Int = 0

    @Option(name: .long, help: "Size of the whole file in bytes.")
    var total: Int?

    @Option(name: .long, help: "Base64-encoded bytes of this chunk.")
    var data: String?

    @Flag(name: .customLong("abort"), help: "Drop a half-sent file instead of writing a chunk.")
    var isAbort = false

    func validate() throws {
      guard UUID(uuidString: surface) != nil else { throw ValidationError("--surface must be a UUID.") }
      guard !isAbort else { return }
      guard offset >= 0 else { throw ValidationError("--offset must not be negative.") }
      guard let total, total >= 0 else { throw ValidationError("--total must be the file's size in bytes.") }
      guard total <= RemoteInbox.maxBytes else {
        throw ValidationError("The file is \(total.formatted(.byteCount(style: .file))); the limit is 25 MB.")
      }
      guard let data, Data(base64Encoded: data) != nil else { throw ValidationError("--data must be base64.") }
    }

    func run() throws {
      let surfaceID = UUID(uuidString: surface) ?? UUID()
      let inbox = RemoteInbox()
      if isAbort {
        inbox.abort(surfaceID: surfaceID, name: name)
        return
      }
      let chunk = Data(base64Encoded: data ?? "") ?? Data()
      let path = try inbox.write(
        .init(data: chunk, offset: offset, total: total ?? 0), surfaceID: surfaceID, name: name, now: Date())
      if let path { print(path) }
    }
  }
}

/// `~/.supacode/remote-inbox/<SURFACE>/`: files the phone sent, under their own
/// (sanitised) names. A file in flight is `.<name>.partial`. Mirrors
/// `RemoteUpload` in SupacodeRemoteKit by hand (the CLI links no shared
/// module). Overridable with `SUPACODE_REMOTE_INBOX_DIR`.
nonisolated struct RemoteInbox {
  static let maxBytes = 25 * 1024 * 1024
  /// A partial file this old belongs to an upload whose phone went away.
  static let stalePartialAge: TimeInterval = 60 * 60

  let root: URL

  init(environment: [String: String] = ProcessInfo.processInfo.environment) {
    if let override = environment["SUPACODE_REMOTE_INBOX_DIR"], !override.isEmpty {
      root = URL(filePath: override, directoryHint: .isDirectory)
    } else {
      root = URL(filePath: RemoteDoctor.home(environment), directoryHint: .isDirectory)
        .appending(path: ".supacode/remote-inbox", directoryHint: .isDirectory)
    }
  }

  /// The surface's folder, named after the canonical (uppercase) UUID like the outbox.
  func folder(_ surfaceID: UUID) -> URL {
    root.appending(path: surfaceID.uuidString, directoryHint: .isDirectory)
  }

  /// One visible path component with no spaces, so the path survives a prompt
  /// unquoted. Mirrors `RemoteUpload.safeName`.
  static func safeName(_ name: String) -> String {
    let last = name.split(separator: "/").last.map(String.init) ?? ""
    let mapped = String(last.map { $0.isLetter || $0.isNumber || "._-".contains($0) ? $0 : "_" })
    let visible = String(mapped.drop { $0 == "." || $0 == "-" })
    guard !visible.isEmpty else { return "file" }
    let ext = (visible as NSString).pathExtension
    let stem = String((visible as NSString).deletingPathExtension.prefix(80))
    return ext.isEmpty || stem.isEmpty ? String(visible.prefix(80)) : "\(stem).\(ext.prefix(16))"
  }

  private func partial(_ folder: URL, _ name: String) -> URL {
    folder.appending(path: ".\(name).partial", directoryHint: .notDirectory)
  }

  /// One upload chunk: `data` lands at byte `offset` of a `total`-byte file.
  struct Chunk {
    let data: Data
    let offset: Int
    let total: Int
  }

  /// Appends `chunk.data` at `chunk.offset`. Returns the final path once the file
  /// is whole, nil while more chunks are due. Any failure removes the partial file.
  func write(_ upload: Chunk, surfaceID: UUID, name: String, now: Date) throws -> String? {
    let chunk = upload.data
    let offset = upload.offset
    let total = upload.total
    guard total <= Self.maxBytes else {
      throw ValidationError("The file is \(total.formatted(.byteCount(style: .file))); the limit is 25 MB.")
    }
    let manager = FileManager.default
    let name = Self.safeName(name)
    let folder = folder(surfaceID)
    try manager.createDirectory(at: folder, withIntermediateDirectories: true)
    removeStalePartials(in: folder, now: now)
    let partial = partial(folder, name)
    let partialPath = partial.path(percentEncoded: false)
    do {
      guard offset + chunk.count <= total else {
        throw ValidationError("\(name) is larger than the phone announced. Send it again.")
      }
      if offset == 0 {
        try? manager.removeItem(at: partial)
        guard manager.createFile(atPath: partialPath, contents: nil) else {
          throw ValidationError("Couldn't create \(name) in the inbox.")
        }
      }
      let size = try? manager.attributesOfItem(atPath: partialPath)[.size] as? Int
      guard size == offset else {
        throw ValidationError("The upload of \(name) is out of step with the Mac. Send it again.")
      }
      let handle = try FileHandle(forWritingTo: partial)
      do {
        try handle.seekToEnd()
        try handle.write(contentsOf: chunk)
        try handle.close()
      } catch {
        try? handle.close()
        throw error
      }
      guard offset + chunk.count == total else { return nil }
      let destination = Self.freeDestination(in: folder, name: name)
      let destinationPath = destination.path(percentEncoded: false)
      guard rename(partialPath, destinationPath) == 0 else {
        throw ValidationError("Couldn't store \(name): \(String(cString: strerror(errno)))")
      }
      return destinationPath
    } catch {
      try? manager.removeItem(at: partial)
      throw error
    }
  }

  func abort(surfaceID: UUID, name: String) {
    try? FileManager.default.removeItem(at: partial(folder(surfaceID), Self.safeName(name)))
  }

  /// `name`, or `stem-2.ext`, `stem-3.ext`… when it's taken: every sent file
  /// keeps its own path, since an earlier prompt may still point at the first.
  static func freeDestination(in folder: URL, name: String) -> URL {
    let manager = FileManager.default
    let ext = (name as NSString).pathExtension
    let stem = (name as NSString).deletingPathExtension
    var candidate = folder.appending(path: name, directoryHint: .notDirectory)
    var copy = 2
    while manager.fileExists(atPath: candidate.path(percentEncoded: false)) {
      let next = ext.isEmpty || stem.isEmpty ? "\(name)-\(copy)" : "\(stem)-\(copy).\(ext)"
      candidate = folder.appending(path: next, directoryHint: .notDirectory)
      copy += 1
    }
    return candidate
  }

  private func removeStalePartials(in folder: URL, now: Date) {
    let manager = FileManager.default
    let names = (try? manager.contentsOfDirectory(atPath: folder.path(percentEncoded: false))) ?? []
    for name in names where name.hasPrefix(".") && name.hasSuffix(".partial") {
      let url = folder.appending(path: name, directoryHint: .notDirectory)
      let modified = try? manager.attributesOfItem(atPath: url.path(percentEncoded: false))[.modificationDate] as? Date
      if let modified, now.timeIntervalSince(modified) > Self.stalePartialAge {
        try? manager.removeItem(at: url)
      }
    }
  }
}
