import ComposableArchitecture
import CoreGraphics
import Foundation
import ImageIO
import SupacodeRemoteKit
import Testing
import UniformTypeIdentifiers

@testable import SupacodeRemote

/// Fork (remote upload): files attached to a message become chips, upload when
/// Send is tapped, and reach Claude as paths under the prompt.
@MainActor
struct ComposerAttachmentTests {
  nonisolated static let inbox = "/Users/dev/.supacode/remote-inbox/S1"

  nonisolated static func outgoing(_ number: Int, _ name: String, isImage: Bool = true) -> OutgoingAttachment {
    OutgoingAttachment(
      id: UUID(number), name: name, bytes: 10 * number, isImage: isImage, url: URL(filePath: "/tmp/out/\(name)"))
  }

  nonisolated static func chatState() -> ClaudeChatFeature.State {
    ClaudeChatFeature.State(surfaceID: "S1", tabTitle: "claude")
  }

  @Test func pickedItemsBecomeChipsAndCanBeRemoved() async {
    let photo = Self.outgoing(1, "photo.jpg")
    let pdf = Self.outgoing(2, "spec.pdf", isImage: false)
    let store = TestStore(initialState: Self.chatState()) {
      ClaudeChatFeature()
    } withDependencies: {
      $0.attachmentClient.prepare = { source in
        switch source {
        case .data(_, let name): #expect(name == "photo.heic")
          return photo
        case .file: return pdf
        }
      }
    }
    // Set through the store: a value set before it exists isn't what it sees.
    store.state.$host.withLock { $0 = RemoteAppFeatureTests.host }
    #expect(!store.state.canSend)
    let picked: [AttachmentSource] = [.data(Data([1]), name: "photo.heic"), .file(URL(filePath: "/tmp/spec.pdf"))]
    await store.send(.attachmentsPicked(picked)) {
      $0.preparingCount = 2
    }
    await store.receive(\.attachmentPrepared.success) {
      $0.preparingCount = 1
      $0.outgoing = [.init(attachment: photo)]
    }
    await store.receive(\.attachmentPrepared.success) {
      $0.preparingCount = 0
      $0.outgoing = [.init(attachment: photo), .init(attachment: pdf)]
    }
    // Files alone are enough to send.
    #expect(store.state.canSend)
    await store.send(.chipRemoveTapped(photo.id)) { $0.outgoing = [.init(attachment: pdf)] }
  }

  @Test func aFileOverTheCapSaysSoAndAddsNoChip() async {
    let store = TestStore(initialState: Self.chatState()) {
      ClaudeChatFeature()
    } withDependencies: {
      $0.attachmentClient.prepare = { _ in throw AttachmentClient.tooLarge("movie.mov", bytes: 30 * 1024 * 1024) }
    }
    store.state.$host.withLock { $0 = RemoteAppFeatureTests.host }
    await store.send(.attachmentsPicked([.file(URL(filePath: "/tmp/movie.mov"))])) { $0.preparingCount = 1 }
    await store.receive(\.attachmentPrepared.failure) {
      $0.preparingCount = 0
      $0.attachmentError = AttachmentClient.tooLarge("movie.mov", bytes: 30 * 1024 * 1024).localizedDescription
    }
    #expect(store.state.attachmentError?.contains("the limit is 25 MB") == true)
    #expect(store.state.outgoing.isEmpty)
  }

  @Test func sendUploadsTheChipsThenTypesThePromptWithTheirPaths() async {
    let photo = Self.outgoing(1, "photo.jpg")
    let pdf = Self.outgoing(2, "spec.pdf", isImage: false)
    let commands = LockIsolated<[String]>([])
    var state = Self.chatState()
    state.draft = "What is in these? "
    state.outgoing = [.init(attachment: photo), .init(attachment: pdf)]
    let store = TestStore(initialState: state) {
      ClaudeChatFeature()
    } withDependencies: {
      $0.attachmentClient.upload = { attachment, surfaceID, _, progress in
        #expect(surfaceID == "S1")
        await progress(0.5)
        await progress(1)
        return "\(Self.inbox)/\(attachment.name)"
      }
      $0.remoteClient.run = { command, _ in
        commands.withValue { $0.append(command) }
        return ""
      }
    }
    store.state.$host.withLock { $0 = RemoteAppFeatureTests.host }
    store.exhaustivity = .off(showSkippedAssertions: false)

    await store.send(.sendTapped) { $0.isUploading = true }
    #expect(!store.state.canSend)
    await store.receive(\.uploadProgress) { $0.outgoing[id: photo.id]?.progress = 0 }
    await store.receive(\.uploadProgress) { $0.outgoing[id: photo.id]?.progress = 0.5 }
    await store.receive(\.uploadProgress) { $0.outgoing[id: photo.id]?.progress = 1 }
    await store.receive(\.uploadFinished) {
      $0.outgoing[id: photo.id]?.progress = nil
      $0.outgoing[id: photo.id]?.remotePath = "\(Self.inbox)/photo.jpg"
    }
    await store.receive(\.uploadFinished) { $0.outgoing[id: pdf.id]?.remotePath = "\(Self.inbox)/spec.pdf" }
    let prompt = "What is in these?\n\nAttached files:\n\(Self.inbox)/photo.jpg\n\(Self.inbox)/spec.pdf"
    await store.receive(\.uploadsCompleted) {
      $0.isUploading = false
      $0.draft = ""
      $0.outgoing = []
      $0.pendingPrompt = prompt
    }
    await store.receive(\.inputFinished)
    #expect(commands.value.first == RemoteAppFeatureTests.host.commands.claudeInput(surfaceID: "S1", text: prompt))
  }

  @Test func anAttachedImageEchoedAsAnImageTagStillRetiresTheBubble() async {
    // Claude Code records "Attached files:\n<inbox>/photo.jpg" as "[Image #1] Attached files:",
    // so the sent text never comes back verbatim. The composer must not stay locked.
    var state = Self.chatState()
    state.transcript.append([RemoteAppFeatureTests.userLine("earlier prompt")])
    state.draft = "next message"
    state.pendingPrompt = "Attached files:\n\(Self.inbox)/photo.jpg"
    #expect(state.pendingPromptBaseline == 1)
    #expect(!state.canSend)
    let store = TestStore(initialState: state) { ClaudeChatFeature() }
    store.exhaustivity = .off(showSkippedAssertions: false)

    let quiet = ClaudeSessionResponse(sessionID: "s1", status: "busy", offset: 20, lines: [], screen: [])
    await store.send(.response(.success(quiet)))
    #expect(store.state.pendingPrompt != nil)

    let echoed = ClaudeSessionResponse(
      sessionID: "s1", status: "busy", offset: 30,
      lines: [RemoteAppFeatureTests.userLine("[Image #1] Attached files:")], screen: [])
    await store.send(.response(.success(echoed)))
    #expect(store.state.pendingPrompt == nil)
    #expect(store.state.pendingPromptBaseline == nil)
    #expect(store.state.canSend)
  }

  @Test func aFailedUploadKeepsTheDraftAndARetrySendsOnlyWhatIsMissing() async {
    let photo = Self.outgoing(1, "photo.jpg")
    let pdf = Self.outgoing(2, "spec.pdf", isImage: false)
    let uploads = LockIsolated<[String]>([])
    let commands = LockIsolated<[String]>([])
    var state = Self.chatState()
    state.draft = "Look"
    state.outgoing = [.init(attachment: photo), .init(attachment: pdf)]
    let store = TestStore(initialState: state) {
      ClaudeChatFeature()
    } withDependencies: {
      $0.attachmentClient.upload = { attachment, _, _, _ in
        let attempt = uploads.withValue {
          $0.append(attachment.name)
          return $0.count
        }
        // The PDF's first try fails.
        if attempt == 2 { throw AttachmentClient.AttachmentError.message("The connection dropped.") }
        return "\(Self.inbox)/\(attachment.name)"
      }
      $0.remoteClient.run = { command, _ in
        commands.withValue { $0.append(command) }
        return ""
      }
    }
    store.state.$host.withLock { $0 = RemoteAppFeatureTests.host }
    store.exhaustivity = .off(showSkippedAssertions: false)

    await store.send(.sendTapped) { $0.isUploading = true }
    await store.receive(\.uploadFinished) { $0.outgoing[id: photo.id]?.remotePath = "\(Self.inbox)/photo.jpg" }
    await store.receive(\.uploadFailed) {
      $0.isUploading = false
      $0.attachmentError = "Couldn't send spec.pdf: The connection dropped."
    }
    #expect(store.state.draft == "Look")
    #expect(store.state.outgoing.map(\.attachment) == [photo, pdf])
    #expect(store.state.pendingPrompt == nil)
    // Nothing was typed into Claude.
    #expect(commands.value.isEmpty)
    #expect(store.state.canSend)

    await store.send(.sendTapped) {
      $0.isUploading = true
      $0.attachmentError = nil
    }
    await store.receive(\.uploadFinished) { $0.outgoing[id: pdf.id]?.remotePath = "\(Self.inbox)/spec.pdf" }
    await store.receive(\.uploadsCompleted) {
      $0.outgoing = []
      $0.pendingPrompt = "Look\n\nAttached files:\n\(Self.inbox)/photo.jpg\n\(Self.inbox)/spec.pdf"
    }
    await store.receive(\.inputFinished)
    // The photo crossed once.
    #expect(uploads.value == ["photo.jpg", "spec.pdf", "spec.pdf"])
  }

  @Test func chipsStayPutWhileUploadingAndFilesDoNotAnswerAQuestion() async {
    var state = Self.chatState()
    state.outgoing = [.init(attachment: Self.outgoing(1, "photo.jpg"))]
    state.isUploading = true
    let store = TestStore(initialState: state) { ClaudeChatFeature() }
    store.state.$host.withLock { $0 = RemoteAppFeatureTests.host }
    await store.send(.chipRemoveTapped(UUID(1)))
    await store.send(.sendTapped)

    var asking = Self.chatState()
    asking.outgoing = [.init(attachment: Self.outgoing(1, "photo.jpg"))]
    asking.screen.choices = [ClaudeScreen.Choice(number: 1, label: "Yes")]
    #expect(!asking.canSend)
    let askingStore = TestStore(initialState: asking) { ClaudeChatFeature() }
    await askingStore.send(.sendTapped)
  }

  // MARK: Preparing and chunking, without the network.

  @Test func aLargePhotoBecomesAScaledDownJPEGAndOtherFilesPassThrough() throws {
    let directory = URL.temporaryDirectory.appending(path: "outgoing-\(UUID().uuidString)")
    let png = try Self.png(width: 4096, height: 1024)
    let photo = try AttachmentClient.prepareFile(.data(png, name: "IMG 0042.png"), into: directory, id: UUID(1))
    #expect(photo.name == "IMG_0042.jpg")
    #expect(photo.isImage)
    let source = try #require(CGImageSourceCreateWithURL(photo.url as CFURL, nil))
    #expect(CGImageSourceGetType(source) as String? == UTType.jpeg.identifier)
    let properties = try #require(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
    #expect(properties[kCGImagePropertyPixelWidth] as? Int == RemoteUpload.photoMaxPixels)
    #expect(photo.bytes == (try Data(contentsOf: photo.url)).count)

    // A screenshot-sized PNG is sent as it is.
    let small = try Self.png(width: 300, height: 200)
    let kept = try AttachmentClient.prepareFile(.data(small, name: "shot.png"), into: directory, id: UUID(2))
    #expect(kept.name == "shot.png")
    #expect(try Data(contentsOf: kept.url) == small)

    let file = directory.appending(path: "notes final.pdf")
    let pdf = Data("%PDF-1.7 not really".utf8)
    try pdf.write(to: file)
    let document = try AttachmentClient.prepareFile(.file(file), into: directory, id: UUID(3))
    #expect(document.name == "notes_final.pdf")
    #expect(!document.isImage)
    #expect(try Data(contentsOf: document.url) == pdf)

    #expect(throws: AttachmentClient.AttachmentError.self) {
      try AttachmentClient.prepareFile(
        .data(Data(count: RemoteUpload.maxBytes + 1), name: "big.bin"), into: directory, id: UUID(4))
    }
  }

  @Test func uploadSendsEveryChunkInOrderAndReturnsTheMacsPath() async throws {
    let directory = URL.temporaryDirectory.appending(path: "outgoing-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let bytes = Data((0..<(RemoteUpload.chunkSize * 2 + 10)).map { UInt8($0 % 256) })
    let url = directory.appending(path: "big.bin")
    try bytes.write(to: url)
    let attachment = OutgoingAttachment(id: UUID(1), name: "big.bin", bytes: bytes.count, isImage: false, url: url)
    let received = LockIsolated(Data())
    let offsets = LockIsolated<[Int]>([])
    let fractions = LockIsolated<[Double]>([])

    let path = try await AttachmentClient.uploadChunks(attachment) { fraction in
      fractions.withValue { $0.append(fraction) }
    } sendChunk: { offset, total, base64 in
      #expect(total == bytes.count)
      offsets.withValue { $0.append(offset) }
      let piece = try #require(Data(base64Encoded: base64))
      received.withValue { $0.append(piece) }
      return offset + piece.count == total ? "\(Self.inbox)/big.bin\n" : ""
    }
    #expect(path == "\(Self.inbox)/big.bin")
    #expect(received.value == bytes)
    #expect(offsets.value == [0, RemoteUpload.chunkSize, RemoteUpload.chunkSize * 2])
    #expect(fractions.value.last == 1)

    // A Mac that never prints the path (an old CLI) is a failure, not a send.
    await #expect(throws: AttachmentClient.AttachmentError.self) {
      try await AttachmentClient.uploadChunks(attachment) { _ in
      } sendChunk: { _, _, _ in "" }
    }
  }

  nonisolated static func png(width: Int, height: Int) throws -> Data {
    let context = try #require(
      CGContext(
        data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    context.setFillColor(CGColor(red: 0.2, green: 0.5, blue: 0.8, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: width / 2, height: height))
    let image = try #require(context.makeImage())
    let data = NSMutableData()
    let destination = try #require(
      CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil))
    CGImageDestinationAddImage(destination, image, nil)
    #expect(CGImageDestinationFinalize(destination))
    return data as Data
  }
}
