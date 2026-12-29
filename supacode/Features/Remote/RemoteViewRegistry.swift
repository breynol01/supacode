import Foundation
import SupacodeRemoteKit

/// Fork (remote pager): which tabs publish a structured view for the companion
/// (`RemoteViewDescriptor`), keyed by surface ID.
///
/// Read once per snapshot. A descriptor whose source file is gone (its process
/// died without cleaning up) is ignored, so a stale file never hides a live
/// terminal behind an empty panel.
enum RemoteViewRegistry {
  static func load(
    home: URL = FileManager.default.homeDirectoryForCurrentUser,
    fileExists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }
  ) -> [UUID: RemoteTabView] {
    let directory = home.appending(path: RemoteViewDescriptor.directory, directoryHint: .isDirectory)
    guard
      let names = try? FileManager.default.contentsOfDirectory(atPath: directory.path(percentEncoded: false))
    else { return [:] }
    let entries = names.compactMap { name -> (String, Data)? in
      guard let data = try? Data(contentsOf: directory.appending(path: name)) else { return nil }
      return (name, data)
    }
    return views(entries: entries, fileExists: fileExists)
  }

  /// `entries` are (file name, contents) pairs from the descriptor directory.
  static func views(entries: [(String, Data)], fileExists: (String) -> Bool) -> [UUID: RemoteTabView] {
    var views: [UUID: RemoteTabView] = [:]
    for (name, data) in entries {
      guard name.hasSuffix(".json"),
        let surfaceID = UUID(uuidString: String(name.dropLast(".json".count))),
        let descriptor = try? JSONDecoder().decode(RemoteViewDescriptor.self, from: data),
        fileExists(descriptor.source)
      else { continue }
      views[surfaceID] = descriptor.kind
    }
    return views
  }
}
