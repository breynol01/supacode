import Foundation
import SupacodeRemoteKit
import Testing

/// Fork (remote upload): the folder the Share Extension leaves files in for
/// the app, and the tab list the app leaves for the extension's picker.
struct RemoteShareInboxTests {
  static func makeInbox() throws -> RemoteShareInbox {
    let root = URL.temporaryDirectory.appending(path: "share-inbox-\(UUID().uuidString)", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    return RemoteShareInbox(root: root)
  }

  static func tab(_ surfaceID: String, title: String, claude: Bool) -> RemoteTab {
    RemoteTab(
      id: "T-\(surfaceID)", title: title, kind: .terminal, isFocused: false, surfaceID: surfaceID,
      agents: claude ? [RemoteAgent(agent: "claude", displayName: "Claude Code", activity: .idle)] : [])
  }

  static func worktree(_ name: String, status: RemoteWorktree.Status, tabs: [RemoteTab]) -> RemoteWorktree {
    RemoteWorktree(
      id: "%2Frepo%2F\(name)", name: name, detail: "", status: status, isFocused: false, isMissing: false,
      agents: [], isWorking: false, hasError: false, backgroundCommands: [], tabs: tabs)
  }

  @Test func targetsAreTheClaudeTabsOfLiveWorktrees() {
    let snapshot = RemoteSnapshot(
      hostName: "Mac", generatedAt: Date(timeIntervalSince1970: 0),
      repositories: [
        RemoteRepository(
          id: "%2Frepo", name: "repo", path: "/repo", remoteHost: nil, isGitRepository: true,
          worktrees: [
            Self.worktree(
              "feature", status: .pinned,
              tabs: [Self.tab("S1", title: "claude", claude: true), Self.tab("S2", title: "zsh", claude: false)]),
            Self.worktree("old", status: .archived, tabs: [Self.tab("S3", title: "claude", claude: true)]),
          ])
      ])
    #expect(
      RemoteShareTarget.targets(in: snapshot) == [
        RemoteShareTarget(surfaceID: "S1", worktreeID: "%2Frepo%2Ffeature", worktreeName: "feature", tabTitle: "claude")
      ])
  }

  @Test func targetsRoundTripAndAnUnchangedListIsNotRewritten() throws {
    let inbox = try Self.makeInbox()
    defer { try? FileManager.default.removeItem(at: inbox.root) }
    #expect(inbox.readTargets().isEmpty)
    let targets = [RemoteShareTarget(surfaceID: "S1", worktreeID: "W1", worktreeName: "feature", tabTitle: "claude")]
    try inbox.writeTargets(targets)
    #expect(inbox.readTargets() == targets)

    let file = inbox.root.appending(path: "targets.json")
    let old = Date(timeIntervalSince1970: 1000)
    try FileManager.default.setAttributes([.modificationDate: old], ofItemAtPath: file.path(percentEncoded: false))
    try inbox.writeTargets(targets)
    let modified = try FileManager.default.attributesOfItem(atPath: file.path(percentEncoded: false))[.modificationDate]
    #expect(modified as? Date == old)
  }

  @Test func aShareShowsOnlyOnceItsManifestIsSavedAndGoesWhenRemoved() throws {
    let inbox = try Self.makeInbox()
    defer { try? FileManager.default.removeItem(at: inbox.root) }
    let now = Date(timeIntervalSince1970: 5000)
    let folder = inbox.directory(forShare: "A")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    try Data([1, 2, 3]).write(to: folder.appending(path: "photo.jpg"))
    // Files are there but the extension hasn't finished.
    #expect(inbox.pending(now: now).isEmpty)

    let share = RemoteSharedItems(
      id: "A", surfaceID: "S1", worktreeID: "W1", text: "https://example.com", files: ["photo.jpg"], createdAt: now)
    try inbox.save(share)
    #expect(inbox.pending(now: now) == [share])
    #expect(try Data(contentsOf: inbox.fileURLs(for: share)[0]) == Data([1, 2, 3]))

    inbox.remove("A")
    #expect(inbox.pending(now: now).isEmpty)
    #expect(!FileManager.default.fileExists(atPath: folder.path(percentEncoded: false)))
  }

  @Test func sharesComeOldestFirstAndStaleOnesAreDropped() throws {
    let inbox = try Self.makeInbox()
    defer { try? FileManager.default.removeItem(at: inbox.root) }
    let now = Date(timeIntervalSince1970: 1_000_000)
    func share(_ id: String, age: TimeInterval) -> RemoteSharedItems {
      RemoteSharedItems(
        id: id, surfaceID: "S1", worktreeID: "W1", text: nil, files: [], createdAt: now.addingTimeInterval(-age))
    }
    try inbox.save(share("new", age: 10))
    try inbox.save(share("older", age: 60))
    try inbox.save(share("stale", age: RemoteShareInbox.maxAge + 1))
    #expect(inbox.pending(now: now).map(\.id) == ["older", "new"])
    #expect(!FileManager.default.fileExists(atPath: inbox.directory(forShare: "stale").path(percentEncoded: false)))
  }
}
