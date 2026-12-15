import PhotosUI
import SupacodeRemoteKit
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// Fork (remote upload): turns what the pickers, the clipboard and a drop hand
/// over into `AttachmentSource`s.
@MainActor
enum AttachmentIntake {
  /// The representation to load from a dropped or pasted item: an image when
  /// it has one, else its file. Plain text (a dragged selection) is left to
  /// the text field, unless the item is a named file.
  static func typeIdentifier(for provider: NSItemProvider) -> String? {
    let types = provider.registeredTypeIdentifiers.compactMap { UTType($0) }
    if let image = types.first(where: { $0.conforms(to: .image) }) { return image.identifier }
    let isNamedFile = provider.suggestedName?.isEmpty == false
    return types.first { type in
      guard type.conforms(to: .data), !type.conforms(to: .url) else { return false }
      return isNamedFile || !type.conforms(to: .text)
    }?.identifier
  }

  static func canAccept(_ providers: [NSItemProvider]) -> Bool {
    providers.contains { typeIdentifier(for: $0) != nil }
  }

  /// Copies the item into the app's temporary folder. Nil for an item that
  /// isn't a file or an image.
  static func source(from provider: NSItemProvider) async throws -> AttachmentSource? {
    guard let type = typeIdentifier(for: provider) else { return nil }
    let suggestedName = provider.suggestedName
    return try await withCheckedThrowingContinuation { continuation in
      _ = provider.loadFileRepresentation(forTypeIdentifier: type) { url, error in
        // The file is gone when this returns: copy it now.
        guard let url else {
          continuation.resume(
            throwing: error ?? AttachmentClient.AttachmentError.message("Couldn't read the item."))
          return
        }
        do {
          let copy = try AttachmentClient.importCopy(of: url, suggestedName: suggestedName)
          continuation.resume(returning: AttachmentSource.file(copy))
        } catch {
          continuation.resume(throwing: error)
        }
      }
    }
  }

  /// Every file or image among `providers`, and the first failure's message.
  static func sources(from providers: [NSItemProvider]) async -> (sources: [AttachmentSource], failure: String?) {
    var sources: [AttachmentSource] = []
    var failure: String?
    for provider in providers {
      do {
        if let source = try await source(from: provider) { sources.append(source) }
      } catch {
        failure = failure ?? error.localizedDescription
      }
    }
    return (sources, failure)
  }

  /// The photo picker's selection, as the bytes Photos holds.
  static func sources(from items: [PhotosPickerItem]) async -> (sources: [AttachmentSource], failure: String?) {
    var sources: [AttachmentSource] = []
    var failure: String?
    for (index, item) in items.enumerated() {
      do {
        guard let data = try await item.loadTransferable(type: Data.self) else {
          failure = failure ?? "Couldn't load a photo."
          continue
        }
        let ext = item.supportedContentTypes.first?.preferredFilenameExtension ?? "jpg"
        sources.append(.data(data, name: "photo-\(index + 1).\(ext)"))
      } catch {
        failure = failure ?? "Couldn't load a photo: \(error.localizedDescription)"
      }
    }
    return (sources, failure)
  }
}

/// The composer's `+`: Photos, Camera, Files and Paste.
struct AttachMenu: View {
  /// Files or images to attach.
  let attach: ([AttachmentSource]) -> Void
  /// Text found on the clipboard by Paste.
  let pasteText: (String) -> Void
  let fail: (String) -> Void

  @State private var isPickingPhotos = false
  @State private var photoItems: [PhotosPickerItem] = []
  @State private var isImportingFiles = false
  @State private var isShowingCamera = false

  var body: some View {
    Menu {
      Button("Photos", systemImage: "photo.on.rectangle") { isPickingPhotos = true }
        .accessibilityIdentifier("attach-photos")
      if UIImagePickerController.isSourceTypeAvailable(.camera) {
        Button("Camera", systemImage: "camera") { isShowingCamera = true }
          .accessibilityIdentifier("attach-camera")
      }
      Button("Files", systemImage: "folder") { isImportingFiles = true }
        .accessibilityIdentifier("attach-files")
      Button("Paste", systemImage: "doc.on.clipboard") { paste() }
        .keyboardShortcut("v", modifiers: .command)
        .accessibilityIdentifier("attach-paste")
    } label: {
      Image(systemName: "plus")
        .font(.title3.weight(.semibold))
        .frame(width: 44, height: 44)
        .contentShape(.circle)
        .glassEffect(.regular.interactive(), in: .circle)
        .accessibilityLabel("Attach")
    }
    .buttonStyle(.plain)
    .help("Attach a photo or file (paste with ⌘V)")
    .accessibilityIdentifier("claude-attach")
    .photosPicker(isPresented: $isPickingPhotos, selection: $photoItems, maxSelectionCount: 10, matching: .images)
    .onChange(of: photoItems) { _, items in
      guard !items.isEmpty else { return }
      photoItems = []
      Task {
        let loaded = await AttachmentIntake.sources(from: items)
        deliver(loaded.sources, loaded.failure)
      }
    }
    .fileImporter(isPresented: $isImportingFiles, allowedContentTypes: [.item], allowsMultipleSelection: true) {
      result in
      switch result {
      case .success(let urls):
        var sources: [AttachmentSource] = []
        var failure: String?
        for url in urls {
          do {
            sources.append(.file(try AttachmentClient.importCopy(of: url)))
          } catch {
            failure = failure ?? error.localizedDescription
          }
        }
        deliver(sources, failure)
      case .failure(let error):
        fail(error.localizedDescription)
      }
    }
    .fullScreenCover(isPresented: $isShowingCamera) {
      CameraPicker { data in
        isShowingCamera = false
        if let data { attach([.data(data, name: "camera-photo.jpg")]) }
      }
      .ignoresSafeArea()
    }
  }

  private func deliver(_ sources: [AttachmentSource], _ failure: String?) {
    if !sources.isEmpty { attach(sources) }
    if let failure { fail(failure) }
  }

  /// Images and files on the clipboard become attachments; plain text goes
  /// into the draft, so ⌘V never swallows it.
  private func paste() {
    let pasteboard = UIPasteboard.general
    let providers = pasteboard.itemProviders
    if AttachmentIntake.canAccept(providers) {
      Task {
        let loaded = await AttachmentIntake.sources(from: providers)
        deliver(loaded.sources, loaded.failure)
      }
    } else if let text = pasteboard.string, !text.isEmpty {
      pasteText(text)
    } else {
      fail("Nothing on the clipboard to attach.")
    }
  }
}

/// The files attached to the draft, above the composer.
struct AttachmentChipRow: View {
  let chips: [ClaudeChatFeature.OutgoingChip]
  let preparingCount: Int
  let isUploading: Bool
  let remove: (OutgoingAttachment.ID) -> Void

  var body: some View {
    ScrollView(.horizontal) {
      HStack(spacing: 8) {
        ForEach(chips) { chip in
          AttachmentChip(chip: chip, isUploading: isUploading) { remove(chip.id) }
        }
        if preparingCount > 0 {
          ProgressView()
            .controlSize(.small)
            .padding(.horizontal, 12)
            .accessibilityLabel("Preparing \(preparingCount) attachment(s)")
        }
      }
      .padding(.vertical, 2)
    }
    .scrollIndicators(.hidden)
    .accessibilityIdentifier("attachment-chips")
  }
}

private struct AttachmentChip: View {
  let chip: ClaudeChatFeature.OutgoingChip
  let isUploading: Bool
  let remove: () -> Void
  @State private var thumbnail: UIImage?

  var body: some View {
    HStack(spacing: 8) {
      Group {
        if let thumbnail {
          Image(uiImage: thumbnail)
            .resizable()
            .scaledToFill()
            .accessibilityHidden(true)
        } else {
          Image(systemName: chip.attachment.isImage ? "photo" : Self.symbol(for: chip.attachment.name))
            .font(.title3)
            .foregroundStyle(.secondary)
            .accessibilityHidden(true)
        }
      }
      .frame(width: 40, height: 40)
      .clipShape(.rect(cornerRadius: 8))
      VStack(alignment: .leading, spacing: 2) {
        Text(chip.attachment.name)
          .font(.footnote.weight(.medium))
          .lineLimit(1)
          .truncationMode(.middle)
        if let progress = chip.progress {
          ProgressView(value: progress)
            .accessibilityLabel("Sending")
        } else {
          Text(status)
            .font(.caption2.monospacedDigit())
            .foregroundStyle(.secondary)
        }
      }
      .frame(maxWidth: 140, alignment: .leading)
      Button("Remove \(chip.attachment.name)", systemImage: "xmark.circle.fill", action: remove)
        .labelStyle(.iconOnly)
        .foregroundStyle(.secondary)
        .buttonStyle(.plain)
        .disabled(isUploading)
        .help("Remove this attachment")
        .accessibilityIdentifier("attachment-chip-remove")
    }
    .padding(.horizontal, 8)
    .padding(.vertical, 6)
    .glassEffect(.regular, in: .rect(cornerRadius: 14))
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("attachment-chip")
    .task(id: chip.attachment.url) {
      guard chip.attachment.isImage else { return }
      let path = chip.attachment.url.path(percentEncoded: false)
      thumbnail = await Task.detached {
        UIImage(contentsOfFile: path)?.preparingThumbnail(of: CGSize(width: 120, height: 120))
      }.value
    }
  }

  private var status: String {
    let size = chip.attachment.bytes.formatted(.byteCount(style: .file))
    return chip.remotePath == nil ? size : "\(size), sent"
  }

  static func symbol(for name: String) -> String {
    let mime = UTType(filenameExtension: (name as NSString).pathExtension)?.preferredMIMEType
    return AttachmentCard.symbol(for: mime ?? "application/octet-stream")
  }
}

/// The files a sent prompt carried, as cards above its text. A file this
/// device sent shows its picture and opens full screen; one sent from another
/// device shows its name.
struct SentAttachmentCards: View {
  let paths: [String]
  let surfaceID: String
  let open: (ClaudeChatFeature.AttachmentViewer) -> Void

  var body: some View {
    ForEach(paths, id: \.self) { path in
      let copy = AttachmentClient.sentCopy(remotePath: path, surfaceID: surfaceID)
      let attachment = Self.attachment(path: path, copy: copy)
      AttachmentCard(
        attachment: attachment,
        preview: attachment.isImage ? copy : nil,
        isOpening: false,
        open: { if let copy { open(ClaudeChatFeature.AttachmentViewer(attachment: attachment, url: copy)) } },
        alignment: .trailing,
        identifier: "sent-attachment-card"
      )
    }
  }

  static func attachment(path: String, copy: URL?) -> RemoteAttachment {
    let name = (path as NSString).lastPathComponent
    let mime = UTType(filenameExtension: (name as NSString).pathExtension)?.preferredMIMEType
    let bytes = copy.flatMap { try? FileManager.default.attributesOfItem(atPath: $0.path(percentEncoded: false)) }
      .flatMap { $0[.size] as? Int }
    return RemoteAttachment(
      id: path, name: name, mime: mime ?? "application/octet-stream", bytes: bytes ?? 0, createdAt: "")
  }
}

/// The system camera, for one photo.
private struct CameraPicker: UIViewControllerRepresentable {
  /// JPEG bytes of the photo, or nil when cancelled.
  let finish: (Data?) -> Void

  func makeUIViewController(context: Context) -> UIImagePickerController {
    let controller = UIImagePickerController()
    controller.sourceType = .camera
    controller.delegate = context.coordinator
    return controller
  }

  func updateUIViewController(_ controller: UIImagePickerController, context: Context) {}

  func makeCoordinator() -> Coordinator { Coordinator(finish: finish) }

  @MainActor
  final class Coordinator: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
    let finish: (Data?) -> Void

    init(finish: @escaping (Data?) -> Void) { self.finish = finish }

    nonisolated deinit {}

    func imagePickerController(
      _ picker: UIImagePickerController, didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]
    ) {
      finish((info[.originalImage] as? UIImage)?.jpegData(compressionQuality: 0.9))
    }

    func imagePickerControllerDidCancel(_ picker: UIImagePickerController) {
      finish(nil)
    }
  }
}

/// Fork (remote upload): the chat's text box. A SwiftUI `TextField` offers
/// Paste only for text, so a copied screenshot couldn't be pasted into it.
/// This text view also offers Paste when the clipboard holds an image, and
/// hands it to `pasteAttachments` as an attachment instead of inserting it.
struct ComposerTextView: UIViewRepresentable {
  @Binding var text: String
  @Binding var isFocused: Bool
  let placeholder: String
  let pasteAttachments: ([NSItemProvider]) -> Void
  var maxLines = 6

  func makeUIView(context: Context) -> PastingTextView {
    let view = PastingTextView()
    view.delegate = context.coordinator
    view.font = .preferredFont(forTextStyle: .body)
    view.adjustsFontForContentSizeCategory = true
    view.backgroundColor = .clear
    view.textContainerInset = .zero
    view.textContainer.lineFragmentPadding = 0
    view.autocapitalizationType = .sentences
    view.isScrollEnabled = false
    view.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    view.accessibilityIdentifier = "claude-composer"
    return view
  }

  func updateUIView(_ view: PastingTextView, context: Context) {
    context.coordinator.parent = self
    if view.text != text { view.text = text }
    view.accessibilityLabel = placeholder
    view.pasteAttachments = pasteAttachments
    if isFocused != view.isFirstResponder {
      let focus = isFocused
      Task { @MainActor in
        if focus { view.becomeFirstResponder() } else { view.resignFirstResponder() }
      }
    }
  }

  func sizeThatFits(_ proposal: ProposedViewSize, uiView: PastingTextView, context: Context) -> CGSize? {
    guard let width = proposal.width, width.isFinite, width > 0 else { return nil }
    let lineHeight = ceil(uiView.font?.lineHeight ?? 20)
    let fitting = ceil(uiView.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height)
    let maxHeight = lineHeight * CGFloat(maxLines)
    let scrolls = fitting > maxHeight
    if uiView.isScrollEnabled != scrolls { uiView.isScrollEnabled = scrolls }
    return CGSize(width: width, height: min(max(fitting, lineHeight), maxHeight))
  }

  func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

  @MainActor
  final class Coordinator: NSObject, UITextViewDelegate {
    var parent: ComposerTextView

    init(parent: ComposerTextView) { self.parent = parent }

    nonisolated deinit {}

    func textViewDidChange(_ textView: UITextView) {
      if parent.text != textView.text { parent.text = textView.text }
    }

    func textViewDidBeginEditing(_ textView: UITextView) {
      if !parent.isFocused { parent.isFocused = true }
    }

    func textViewDidEndEditing(_ textView: UITextView) {
      if parent.isFocused { parent.isFocused = false }
    }
  }
}

/// A text view whose Paste (edit menu or ⌘V) turns a clipboard image into an
/// attachment. Text pastes as usual.
final class PastingTextView: UITextView {
  var pasteAttachments: (([NSItemProvider]) -> Void)?

  nonisolated deinit {}

  /// `hasImages` reads only what kind of item is there, so it asks no
  /// permission; reading the image happens on the user's own Paste.
  private var clipboardHasImage: Bool { pasteAttachments != nil && UIPasteboard.general.hasImages }

  override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
    if action == #selector(paste(_:)), clipboardHasImage { return true }
    return super.canPerformAction(action, withSender: sender)
  }

  override func paste(_ sender: Any?) {
    guard clipboardHasImage, let pasteAttachments else { return super.paste(sender) }
    pasteAttachments(UIPasteboard.general.itemProviders)
  }
}
