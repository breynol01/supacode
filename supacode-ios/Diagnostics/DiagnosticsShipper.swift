import Dependencies
import Foundation
import SupacodeRemoteKit

/// Sends pending reports and the breadcrumb log to the Mac over the existing
/// SSH connection (`supacode remote diagnostics upload`), so a failure can be
/// read on the Mac without touching the phone.
nonisolated struct DiagnosticsShipper: Sendable {
  struct Item: Equatable, Sendable {
    var name: String
    var data: Data
    /// Deleted from the phone once the Mac has it.
    var localURL: URL?
  }

  /// Base64 characters per command. Well under sshd's and the shell's limits.
  static let chunkSize = 48 * 1024

  /// Reports waiting to go, then the current breadcrumbs.
  var items: @Sendable () -> [Item]
  var delivered: @Sendable (Item) -> Void

  /// Uploads every item through `run`; returns how many arrived. An item that
  /// fails stays pending for the next connection.
  func ship(
    device: String,
    commands: RemoteCommandBuilder,
    run: @Sendable (String) async throws -> Void
  ) async -> Int {
    var count = 0
    for item in items() {
      do {
        for command in Self.commands(for: item, device: device, builder: commands) {
          try await run(command)
        }
        delivered(item)
        count += 1
      } catch {
        DiagnosticsStore.log("diagnostics", "upload of \(item.name) failed: \(error.localizedDescription)")
      }
    }
    return count
  }

  static func commands(for item: Item, device: String, builder: RemoteCommandBuilder) -> [String] {
    let encoded = item.data.base64EncodedString()
    guard !encoded.isEmpty else {
      return [builder.diagnosticsUpload(device: device, name: item.name, base64: "", append: false)]
    }
    var commands: [String] = []
    var start = encoded.startIndex
    while start < encoded.endIndex {
      let end = encoded.index(start, offsetBy: chunkSize, limitedBy: encoded.endIndex) ?? encoded.endIndex
      commands.append(
        builder.diagnosticsUpload(
          device: device, name: item.name, base64: String(encoded[start..<end]), append: !commands.isEmpty))
      start = end
    }
    return commands
  }
}

extension DiagnosticsShipper: DependencyKey {
  static let liveValue = DiagnosticsShipper(
    items: {
      let pending = DiagnosticsStore.pendingFiles().compactMap { url in
        (try? Data(contentsOf: url)).map { Item(name: url.lastPathComponent, data: $0, localURL: url) }
      }
      // One rolling copy on the Mac, replaced on every upload.
      // Fork (activity log): today's and yesterday's events, also replaced each time.
      let activity = DiagnosticsStore.recentActivityFiles().compactMap { url in
        (try? Data(contentsOf: url)).map { Item(name: url.lastPathComponent, data: $0, localURL: nil) }
      }
      return pending + [Item(name: "breadcrumbs.log", data: DiagnosticsStore.breadcrumbs(), localURL: nil)]
        + activity
    },
    delivered: { item in
      if let url = item.localURL { DiagnosticsStore.removePending(url) }
    }
  )

  static let testValue = DiagnosticsShipper(items: { [] }, delivered: { _ in })
}

extension DependencyValues {
  var diagnosticsShipper: DiagnosticsShipper {
    get { self[DiagnosticsShipper.self] }
    set { self[DiagnosticsShipper.self] = newValue }
  }
}
