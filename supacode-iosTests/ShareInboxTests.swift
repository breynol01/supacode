import ComposableArchitecture
import Foundation
import SupacodeRemoteKit
import Testing

@testable import SupacodeRemote

/// Fork (remote upload): what "Share → Supacode Remote" saved opens its chat
/// with the files as chips and the text in the draft.
@MainActor
struct ShareInboxTests {
  nonisolated static func share(_ id: String = "A", surfaceID: String = "S1") -> RemoteSharedItems {
    RemoteSharedItems(
      id: id, surfaceID: surfaceID, worktreeID: RemoteAppFeatureTests.worktreeID, text: "https://example.com",
      files: ["photo.jpg"], createdAt: Date(timeIntervalSince1970: 0))
  }

  @Test func aSavedShareOpensItsChatWithTheFilesAsChips() async {
    let photo = ComposerAttachmentTests.outgoing(1, "photo.jpg")
    let source = AttachmentSource.file(URL(filePath: "/tmp/import-1/photo.jpg"))
    let claimed = LockIsolated<[String]>([])
    var state = RemoteAppFeature.State()
    state.snapshot = RemoteAppFeatureTests.snapshot(tabs: [RemoteAppFeatureTests.tab, RemoteAppFeatureTests.claudeTab])
    let store = TestStore(initialState: state) {
      RemoteAppFeature()
    } withDependencies: {
      $0.remoteClient.snapshot = { _ in
        RemoteAppFeatureTests.snapshot(tabs: [RemoteAppFeatureTests.tab, RemoteAppFeatureTests.claudeTab])
      }
      $0.shareInboxClient.pending = { [Self.share()] }
      $0.shareInboxClient.claim = { share in
        claimed.withValue { $0.append(share.id) }
        return [source]
      }
      $0.attachmentClient.prepare = { _ in photo }
    }
    store.state.$host.withLock { $0 = RemoteAppFeatureTests.host }
    store.exhaustivity = .off

    await store.send(.sharedItemsCheck)
    await store.receive(\.sharedItemsFound) {
      $0.selectedWorktreeID = RemoteAppFeatureTests.worktreeID
      $0.pendingShares = []
    }
    #expect(store.state.pager?.selection == "S1")
    await store.receive(\.sharedItemsClaimed)
    await store.receive(\.pager.presented.live.presented.chat.attachmentPrepared.success)
    #expect(claimed.value == ["A"])
    #expect(store.state.pager?.live?.chat?.draft == "https://example.com")
    #expect(store.state.pager?.live?.chat?.outgoing.map(\.attachment) == [photo])
    // A check that read the inbox before the claim emptied it changes nothing.
    await store.send(.sharedItemsFound([Self.share()]))
    #expect(store.state.pendingShares.isEmpty)
    #expect(store.state.pendingOpen == nil)
    await store.skipInFlightEffects()
  }

  @Test func aShareForAClosedTabWaitsAndIsNotOpenedTwice() async {
    var state = RemoteAppFeature.State()
    state.snapshot = RemoteAppFeatureTests.snapshot(tabs: [RemoteAppFeatureTests.claudeTab])
    let store = TestStore(initialState: state) {
      RemoteAppFeature()
    } withDependencies: {
      $0.remoteClient.snapshot = { _ in RemoteAppFeatureTests.snapshot(tabs: [RemoteAppFeatureTests.claudeTab]) }
      $0.continuousClock = TestClock()
    }
    store.state.$host.withLock { $0 = RemoteAppFeatureTests.host }
    store.exhaustivity = .off

    let gone = Self.share("B", surfaceID: "GONE")
    await store.send(.sharedItemsFound([gone])) {
      $0.pendingShares = [gone]
      $0.pendingOpen = .surface(worktreeID: RemoteAppFeatureTests.worktreeID, surfaceID: "GONE")
    }
    await store.receive(\.snapshotResponse.success)
    #expect(store.state.pager == nil)
    // Found again on the next foreground: still waiting, nothing moves.
    await store.send(.sharedItemsFound([gone]))
    #expect(store.state.pendingShares == [gone])
    await store.skipInFlightEffects()
  }

  @Test func sharedTextJoinsTheDraft() async {
    var state = ComposerAttachmentTests.chatState()
    state.draft = "Look at this"
    let store = TestStore(initialState: state) { ClaudeChatFeature() }
    await store.send(.sharedItemsReceived(text: " https://example.com\n", sources: [])) {
      $0.draft = "Look at this\nhttps://example.com"
    }
    await store.receive(\.attachmentsPicked)
  }

  @Test func claimingMovesTheFilesOutAndEmptiesTheInbox() throws {
    let manager = FileManager.default
    let root = URL.temporaryDirectory.appending(path: "share-claim-\(UUID().uuidString)", directoryHint: .isDirectory)
    defer { try? manager.removeItem(at: root) }
    let inbox = RemoteShareInbox(root: root.appending(path: "inbox", directoryHint: .isDirectory))
    let share = Self.share()
    let folder = inbox.directory(forShare: share.id)
    try manager.createDirectory(at: folder, withIntermediateDirectories: true)
    try Data([7, 8, 9]).write(to: folder.appending(path: "photo.jpg"))
    try inbox.save(share)

    let sources = ShareInboxClient.claim(share, from: inbox, into: root.appending(path: "out"))
    guard case .file(let url) = sources.first, sources.count == 1 else {
      Issue.record("expected one file, got \(sources)")
      return
    }
    #expect(url.lastPathComponent == "photo.jpg")
    #expect(url.deletingLastPathComponent().lastPathComponent.hasPrefix("import-"))
    #expect(try Data(contentsOf: url) == Data([7, 8, 9]))
    #expect(inbox.pending(now: share.createdAt).isEmpty)
    #expect(!manager.fileExists(atPath: folder.path(percentEncoded: false)))
  }
}
