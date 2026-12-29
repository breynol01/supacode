import Foundation

/// Fork (remote upload): a Claude tab the share sheet can send to. The app
/// writes the list after each snapshot; the Share Extension, which has no
/// connection to the Mac, reads it.
public struct RemoteShareTarget: Codable, Equatable, Identifiable, Sendable {
  public var surfaceID: String
  public var worktreeID: String
  public var worktreeName: String
  public var tabTitle: String

  public var id: String { surfaceID }

  public init(surfaceID: String, worktreeID: String, worktreeName: String, tabTitle: String) {
    self.surfaceID = surfaceID
    self.worktreeID = worktreeID
    self.worktreeName = worktreeName
    self.tabTitle = tabTitle
  }

  /// Every Claude Code tab of the worktrees that aren't archived.
  public static func targets(in snapshot: RemoteSnapshot) -> [RemoteShareTarget] {
    snapshot.repositories.flatMap(\.worktrees)
      .filter { $0.status != .archived }
      .flatMap { worktree in
        worktree.tabs.filter(\.runsClaude).map {
          RemoteShareTarget(
            surfaceID: $0.surfaceID, worktreeID: worktree.id, worktreeName: worktree.name, tabTitle: $0.title)
        }
      }
  }
}

/// What one "Share → Supacode Remote" left for the app: files and text for one tab.
public struct RemoteSharedItems: Codable, Equatable, Identifiable, Sendable {
  /// Also the name of the folder holding `files`.
  public var id: String
  public var surfaceID: String
  public var worktreeID: String
  /// Shared text or links, for the draft.
  public var text: String?
  /// File names inside the share's folder.
  public var files: [String]
  public var createdAt: Date

  public init(id: String, surfaceID: String, worktreeID: String, text: String?, files: [String], createdAt: Date) {
    self.id = id
    self.surfaceID = surfaceID
    self.worktreeID = worktreeID
    self.text = text
    self.files = files
    self.createdAt = createdAt
  }
}

/// The folder the app and its Share Extension both see (their App Group
/// container on the device).
public struct RemoteShareInbox: Sendable {
  /// Info.plist key, in the app and the extension, holding the App Group ID.
  public static let appGroupInfoKey = "SupacodeRemoteAppGroup"
  /// The app's URL scheme; the extension opens it to bring the app forward.
  public static let openURL = "supacode-remote://share"
  /// A share nobody collected (its tab closed) is dropped after this long.
  public static let maxAge: TimeInterval = 24 * 60 * 60

  public var root: URL

  public init(root: URL) {
    self.root = root
  }

  /// The inbox in this bundle's App Group container; nil when the build has
  /// no App Group (the simulator's unit-test host, a misconfigured signing).
  public static func appGroup(bundle: Bundle = .main) -> RemoteShareInbox? {
    guard let group = bundle.object(forInfoDictionaryKey: appGroupInfoKey) as? String, !group.isEmpty,
      let container = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group)
    else { return nil }
    return RemoteShareInbox(root: container.appending(path: "ShareInbox", directoryHint: .isDirectory))
  }

  private var targetsURL: URL { root.appending(path: "targets.json", directoryHint: .notDirectory) }
  private var sharesURL: URL { root.appending(path: "shares", directoryHint: .isDirectory) }

  /// The folder a share's files go in.
  public func directory(forShare id: String) -> URL {
    sharesURL.appending(path: id, directoryHint: .isDirectory)
  }

  private func manifestURL(forShare id: String) -> URL {
    directory(forShare: id).appending(path: "share.json", directoryHint: .notDirectory)
  }

  public func fileURLs(for share: RemoteSharedItems) -> [URL] {
    let folder = directory(forShare: share.id)
    return share.files.map { folder.appending(path: $0, directoryHint: .notDirectory) }
  }

  /// Rewrites the list only when it changed (the app calls this every poll).
  public func writeTargets(_ targets: [RemoteShareTarget]) throws {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys]
    let data = try encoder.encode(targets)
    if (try? Data(contentsOf: targetsURL)) == data { return }
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    try data.write(to: targetsURL, options: .atomic)
  }

  public func readTargets() -> [RemoteShareTarget] {
    guard let data = try? Data(contentsOf: targetsURL) else { return [] }
    return (try? JSONDecoder().decode([RemoteShareTarget].self, from: data)) ?? []
  }

  /// Records a share whose files are already in `directory(forShare:)`. The
  /// manifest is written last, so the app never sees a half-copied share.
  public func save(_ share: RemoteSharedItems) throws {
    try FileManager.default.createDirectory(at: directory(forShare: share.id), withIntermediateDirectories: true)
    try JSONEncoder().encode(share).write(to: manifestURL(forShare: share.id), options: .atomic)
  }

  /// Shares waiting for the app, oldest first. Drops the ones older than `maxAge`.
  public func pending(now: Date = Date()) -> [RemoteSharedItems] {
    let manager = FileManager.default
    let ids = (try? manager.contentsOfDirectory(atPath: sharesURL.path(percentEncoded: false))) ?? []
    var shares: [RemoteSharedItems] = []
    for id in ids {
      guard let data = try? Data(contentsOf: manifestURL(forShare: id)),
        let share = try? JSONDecoder().decode(RemoteSharedItems.self, from: data), share.id == id
      else { continue }
      if now.timeIntervalSince(share.createdAt) > Self.maxAge {
        remove(id)
      } else {
        shares.append(share)
      }
    }
    return shares.sorted { $0.createdAt < $1.createdAt }
  }

  public func remove(_ id: String) {
    try? FileManager.default.removeItem(at: directory(forShare: id))
  }
}
