import Dependencies
import Foundation
import SupacodeRemoteKit

/// Fork (remote upload): the app's side of "Share → Supacode Remote". The
/// Share Extension has no connection to the Mac, so the app leaves it the
/// list of Claude tabs and collects what it saved for one of them.
struct ShareInboxClient: Sendable {
  /// Publishes the Claude tabs the extension's picker offers.
  var saveTargets: @Sendable (_ targets: [RemoteShareTarget]) async -> Void
  /// Shares the extension saved that the app hasn't collected, oldest first.
  var pending: @Sendable () async -> [RemoteSharedItems]
  /// Moves a share's files out of the inbox, ready to prepare as chips.
  var claim: @Sendable (_ share: RemoteSharedItems) async -> [AttachmentSource]
}

extension ShareInboxClient: DependencyKey {
  static let liveValue = ShareInboxClient(
    saveTargets: { targets in
      try? RemoteShareInbox.appGroup()?.writeTargets(targets)
    },
    pending: {
      RemoteShareInbox.appGroup()?.pending() ?? []
    },
    claim: { share in
      guard let inbox = RemoteShareInbox.appGroup() else { return [] }
      return claim(share, from: inbox, into: AttachmentClient.outgoingDirectory)
    }
  )

  static let testValue = ShareInboxClient(
    saveTargets: { _ in },
    pending: { [] },
    claim: { _ in [] }
  )

  /// Each file moves into its own `import-` folder, which `prepareFile`
  /// removes once the chip's copy exists; then the share leaves the inbox.
  static func claim(_ share: RemoteSharedItems, from inbox: RemoteShareInbox, into directory: URL) -> [AttachmentSource]
  {
    let manager = FileManager.default
    var sources: [AttachmentSource] = []
    for url in inbox.fileURLs(for: share) {
      let folder = directory.appending(path: "import-\(UUID().uuidString)", directoryHint: .isDirectory)
      let name = RemoteUpload.safeName(url.lastPathComponent)
      let destination = folder.appending(path: name, directoryHint: .notDirectory)
      do {
        try manager.createDirectory(at: folder, withIntermediateDirectories: true)
        try manager.moveItem(at: url, to: destination)
        sources.append(.file(destination))
      } catch {
        try? manager.removeItem(at: folder)
      }
    }
    inbox.remove(share.id)
    return sources
  }
}

extension DependencyValues {
  var shareInboxClient: ShareInboxClient {
    get { self[ShareInboxClient.self] }
    set { self[ShareInboxClient.self] = newValue }
  }
}
