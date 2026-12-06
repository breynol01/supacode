import ComposableArchitecture
import Foundation
import SupacodeRemoteKit
import Testing

@testable import SupacodeRemote

/// Fork (remote send): files the Mac sent show up in the chat, load their
/// preview when seen, and open full screen when tapped.
@MainActor
struct AttachmentTests {
  nonisolated static let photo = RemoteAttachment(
    id: "1-ab", name: "grid.png", caption: "Tape Color grid", mime: "image/png", bytes: 9,
    createdAt: "2026-12-05T20:00:10.000Z", previewBytes: 4)

  nonisolated static let pdf = RemoteAttachment(
    id: "2-cd", name: "spec.pdf", mime: "application/pdf", bytes: 5, createdAt: "2026-12-05T20:01:00.000Z")

  nonisolated static func response(_ attachments: [RemoteAttachment]) -> String {
    let response = ClaudeSessionResponse(
      sessionID: "s1", status: "idle", offset: 1, lines: [], screen: [], attachments: attachments)
    return String(decoding: try! JSONEncoder().encode(response), as: UTF8.self)
  }

  @Test func pollAddsSentFilesToTheChatOnce() async {
    let store = TestStore(initialState: ClaudeChatFeature.State(surfaceID: "S1", tabTitle: "claude")) {
      ClaudeChatFeature()
    } withDependencies: {
      $0.remoteClient.run = { _, _ in Self.response([Self.photo, Self.pdf]) }
    }
    store.state.$host.withLock { $0 = RemoteAppFeatureTests.host }
    store.exhaustivity = .off
    await store.send(.poll)
    await store.receive(\.response.success)
    await store.send(.poll)
    await store.receive(\.response.success)
    #expect(Array(store.state.attachments.ids) == ["1-ab", "2-cd"])
    #expect(store.state.transcript.items == [.attachment(Self.photo), .attachment(Self.pdf)])
  }

  @Test func seeingAPhotoLoadsItsPreviewAndTappingOpensTheOriginal() async {
    let requests = LockIsolated<[RemoteAttachment.Variant]>([])
    var state = ClaudeChatFeature.State(surfaceID: "S1", tabTitle: "claude")
    state.attachments = [Self.photo, Self.pdf]
    let store = TestStore(initialState: state) {
      ClaudeChatFeature()
    } withDependencies: {
      $0.attachmentClient.load = { attachment, variant, surfaceID, _ in
        requests.withValue { $0.append(variant) }
        #expect(surfaceID == "S1")
        return URL(filePath: "/tmp/\(attachment.id).\(variant.rawValue)")
      }
    }

    await store.send(.attachmentAppeared("1-ab"))
    await store.receive(\.attachmentLoaded) { $0.previews["1-ab"] = URL(filePath: "/tmp/1-ab.preview") }
    // Seen again: already loaded, nothing fetched.
    await store.send(.attachmentAppeared("1-ab"))
    // A PDF has no preview to load.
    await store.send(.attachmentAppeared("2-cd"))

    await store.send(.attachmentTapped("1-ab")) { $0.openingAttachments = ["1-ab"] }
    await store.receive(\.attachmentLoaded) {
      $0.openingAttachments = []
      $0.viewer = .init(attachment: Self.photo, url: URL(filePath: "/tmp/1-ab.original"))
    }
    await store.send(.binding(.set(\.viewer, nil))) { $0.viewer = nil }
    #expect(requests.value == [.preview, .original])
  }

  @Test func aFailedDownloadSaysSoAndAFailedPreviewIsNotRetried() async {
    var state = ClaudeChatFeature.State(surfaceID: "S1", tabTitle: "claude")
    state.attachments = [Self.photo]
    let store = TestStore(initialState: state) {
      ClaudeChatFeature()
    } withDependencies: {
      $0.attachmentClient.load = { _, _, _, _ in throw AttachmentClient.AttachmentError.message("gone") }
    }
    await store.send(.attachmentAppeared("1-ab"))
    await store.receive(\.attachmentLoaded) { $0.failedPreviews = ["1-ab"] }
    await store.send(.attachmentAppeared("1-ab"))
    await store.send(.attachmentTapped("1-ab")) { $0.openingAttachments = ["1-ab"] }
    await store.receive(\.attachmentLoaded) {
      $0.openingAttachments = []
      $0.error = "Couldn't open the file: gone"
    }
  }

  @Test func downloadReassemblesChunksAndReusesTheCache() async throws {
    let directory = URL.temporaryDirectory.appending(path: "attachments-\(UUID().uuidString)")
    let bytes = Data((0..<(AttachmentClient.chunkSize + 10)).map { UInt8($0 % 256) })
    let attachment = RemoteAttachment(
      id: "3-ef", name: "big file.bin", mime: "application/octet-stream", bytes: bytes.count,
      createdAt: "2026-12-05T20:00:00Z")
    let reads = LockIsolated<[Int]>([])
    let read: (Int, Int) async throws -> String = { offset, length in
      reads.withValue { $0.append(offset) }
      return bytes[offset..<(offset + length)].base64EncodedString() + "\n"
    }

    let url = try await AttachmentClient.download(
      attachment, variant: .original, surfaceID: "s1", into: directory, readChunk: read)
    #expect(try Data(contentsOf: url) == bytes)
    #expect(url.lastPathComponent == "big file.bin")
    #expect(reads.value == [0, AttachmentClient.chunkSize])

    _ = try await AttachmentClient.download(
      attachment, variant: .original, surfaceID: "s1", into: directory, readChunk: read)
    #expect(reads.value.count == 2)

    await #expect(throws: AttachmentClient.AttachmentError.self) {
      try await AttachmentClient.download(
        attachment, variant: .preview, surfaceID: "s1", into: directory, readChunk: read)
    }
  }
}
