import Darwin
import Foundation

/// Fork (remote send): keeps the outbox from growing for good. Runs after each
/// `remote send`, best effort: a folder it can't prune is reported and skipped.
nonisolated struct RemoteOutboxPruner {
  static let orphanFolderAge: TimeInterval = 7 * 24 * 60 * 60
  static let recordAge: TimeInterval = 30 * 24 * 60 * 60
  static let maxTotalBytes = 500 * 1024 * 1024

  let root: URL
  let now: Date
  /// Surfaces that still have a tab. Nil when the app couldn't say, which
  /// keeps every folder.
  let liveSurfaceIDs: Set<UUID>?
  /// The record the current send just wrote; the size cap never takes it.
  let keepID: String

  /// One `index.jsonl` line. `id` is nil for a line that isn't a record; such
  /// lines are carried over untouched.
  private struct Line {
    let raw: Data
    let id: String?
    let date: Date?
  }

  private struct Folder {
    let url: URL
    var lines: [Line]
    /// Sizes of the folder's files other than the index, by name.
    var fileBytes: [String: Int]
    var isDirty = false

    var bytes: Int {
      fileBytes.values.reduce(0, +) + lines.reduce(0) { $0 + $1.raw.count + 1 }
    }
  }

  private struct Candidate {
    let folder: Int
    let id: String
    let date: Date
  }

  /// Returns one line per thing that couldn't be pruned.
  func prune() -> [String] {
    let names: [String]
    do {
      names = try FileManager.default.contentsOfDirectory(atPath: root.path(percentEncoded: false))
    } catch {
      return [error.localizedDescription]
    }
    var problems: [String] = []
    var folders: [Folder] = []
    for name in names {
      guard let surfaceID = UUID(uuidString: name) else { continue }
      let url = root.appending(path: name, directoryHint: .isDirectory)
      do {
        guard try !removeIfOrphaned(url, surfaceID: surfaceID) else { continue }
        var folder = try load(url)
        let expired = folder.lines.compactMap { line -> String? in
          guard let id = line.id, id != keepID, let date = line.date,
            now.timeIntervalSince(date) > Self.recordAge
          else { return nil }
          return id
        }
        for id in expired {
          do { try drop(id, from: &folder) } catch { problems.append("\(name): \(error.localizedDescription)") }
        }
        folders.append(folder)
      } catch {
        problems.append("\(name): \(error.localizedDescription)")
      }
    }
    capTotalBytes(&folders, problems: &problems)
    for folder in folders where folder.isDirty {
      do { try writeIndex(folder) } catch {
        problems.append("\(folder.url.lastPathComponent): \(error.localizedDescription)")
      }
    }
    return problems
  }

  // MARK: Passes.

  /// Removes the folder of a surface that is gone once nothing in it has
  /// changed for `orphanFolderAge`.
  private func removeIfOrphaned(_ url: URL, surfaceID: UUID) throws -> Bool {
    guard let liveSurfaceIDs, !liveSurfaceIDs.contains(surfaceID) else { return false }
    let manager = FileManager.default
    let names = try manager.contentsOfDirectory(atPath: url.path(percentEncoded: false))
    let dated = names.isEmpty ? [url] : names.map { url.appending(path: $0) }
    let newest = try dated.map { item -> Date in
      try manager.attributesOfItem(atPath: item.path(percentEncoded: false))[.modificationDate] as? Date ?? now
    }.max()
    guard let newest, now.timeIntervalSince(newest) > Self.orphanFolderAge else { return false }
    for name in names {
      try manager.removeItem(at: url.appending(path: name))
    }
    // Not recursive: a file a concurrent send just stored keeps its folder.
    guard rmdir(url.path(percentEncoded: false)) == 0 || errno == ENOENT else { throw Self.posixError() }
    return true
  }

  /// Drops the oldest records anywhere until the outbox fits `maxTotalBytes`.
  private func capTotalBytes(_ folders: inout [Folder], problems: inout [String]) {
    var total = folders.reduce(0) { $0 + $1.bytes }
    guard total > Self.maxTotalBytes else { return }
    var candidates: [Candidate] = []
    for (index, folder) in folders.enumerated() {
      for line in folder.lines {
        guard let id = line.id, id != keepID else { continue }
        candidates.append(Candidate(folder: index, id: id, date: line.date ?? .distantPast))
      }
    }
    candidates.sort { $0.date < $1.date }
    for candidate in candidates {
      guard total > Self.maxTotalBytes else { return }
      let before = folders[candidate.folder].bytes
      do {
        try drop(candidate.id, from: &folders[candidate.folder])
      } catch {
        problems.append("\(folders[candidate.folder].url.lastPathComponent): \(error.localizedDescription)")
      }
      total -= before - folders[candidate.folder].bytes
    }
  }

  // MARK: Folder.

  private func load(_ url: URL) throws -> Folder {
    let manager = FileManager.default
    let index = url.appending(path: RemoteOutbox.indexName)
    var lines: [Line] = []
    if manager.fileExists(atPath: index.path(percentEncoded: false)) {
      lines = try Data(contentsOf: index).split(separator: 0x0A).map { Self.line(Data($0)) }
    }
    var fileBytes: [String: Int] = [:]
    for name in try manager.contentsOfDirectory(atPath: url.path(percentEncoded: false))
    where name != RemoteOutbox.indexName {
      let attributes = try manager.attributesOfItem(atPath: url.appending(path: name).path(percentEncoded: false))
      guard attributes[.type] as? FileAttributeType == .typeRegular else { continue }
      fileBytes[name] = attributes[.size] as? Int ?? 0
    }
    return Folder(url: url, lines: lines, fileBytes: fileBytes)
  }

  private static func line(_ raw: Data) -> Line {
    guard let record = try? JSONSerialization.jsonObject(with: raw) as? [String: Any],
      let id = record[RemoteOutbox.Key.id] as? String, RemoteOutbox.isSafeID(id)
    else { return Line(raw: raw, id: nil, date: nil) }
    let stamp = record[RemoteOutbox.Key.createdAt] as? String
    let created = stamp.flatMap { try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse($0) }
    // IDs start with the send time in milliseconds.
    let millis = id.split(separator: "-").first.flatMap { Double($0) }
    return Line(raw: raw, id: id, date: created ?? millis.map { Date(timeIntervalSince1970: $0 / 1000) })
  }

  /// Files first, so a failure leaves a record whose read answers "no longer
  /// on the Mac" rather than files no record points to.
  private func drop(_ id: String, from folder: inout Folder) throws {
    for variant in [RemoteOutbox.Variant.original, .preview] {
      let name = "\(id).\(variant.rawValue)"
      let path = folder.url.appending(path: name).path(percentEncoded: false)
      guard unlink(path) == 0 || errno == ENOENT else { throw Self.posixError() }
      folder.fileBytes[name] = nil
    }
    folder.lines.removeAll { $0.id == id }
    folder.isDirty = true
  }

  /// Temp file, then rename, so a reader sees the old index or the new one.
  private func writeIndex(_ folder: Folder) throws {
    let index = folder.url.appending(path: RemoteOutbox.indexName)
    guard !folder.lines.isEmpty else {
      guard unlink(index.path(percentEncoded: false)) == 0 || errno == ENOENT else { throw Self.posixError() }
      // Fails, harmlessly, while the folder still holds files.
      rmdir(folder.url.path(percentEncoded: false))
      return
    }
    var data = Data()
    for line in folder.lines {
      data.append(line.raw)
      data.append(0x0A)
    }
    let temporary = index.appendingPathExtension("tmp")
    do {
      try data.write(to: temporary)
      guard rename(temporary.path(percentEncoded: false), index.path(percentEncoded: false)) == 0 else {
        throw Self.posixError()
      }
    } catch {
      try? FileManager.default.removeItem(at: temporary)
      throw error
    }
  }

  private static func posixError() -> NSError {
    NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
  }
}
