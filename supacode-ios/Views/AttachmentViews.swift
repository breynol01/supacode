import QuickLook
import SupacodeRemoteKit
import SwiftUI
import UIKit

/// Fork (remote send): a file the Mac sent with `supacode remote send`, as a
/// card in the chat. Images show their preview; tapping opens the original.
struct AttachmentCard: View {
  let attachment: RemoteAttachment
  let preview: URL?
  let isOpening: Bool
  let open: () -> Void

  var body: some View {
    Button(action: open) {
      VStack(alignment: .leading, spacing: 8) {
        if attachment.isImage {
          thumbnail
        } else {
          Label(attachment.name, systemImage: Self.symbol(for: attachment.mime))
            .font(.body.weight(.medium))
            .lineLimit(2)
        }
        HStack(spacing: 6) {
          if let caption = attachment.caption {
            Text(caption).font(.subheadline).foregroundStyle(.primary)
          } else if attachment.isImage {
            Text(attachment.name).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
          }
          Spacer(minLength: 0)
          if isOpening {
            ProgressView().controlSize(.small)
          } else {
            Text(attachment.bytes.formatted(.byteCount(style: .file)))
              .font(.caption.monospacedDigit())
              .foregroundStyle(.secondary)
          }
        }
      }
      .padding(10)
      .frame(maxWidth: 320, alignment: .leading)
      .background(.quaternary.opacity(0.5), in: .rect(cornerRadius: 14))
      .contentShape(.rect(cornerRadius: 14))
    }
    .buttonStyle(.plain)
    .frame(maxWidth: .infinity, alignment: .leading)
    .accessibilityLabel(accessibilityText)
    .accessibilityHint("Opens the file full screen.")
    .accessibilityIdentifier("attachment-card")
  }

  @ViewBuilder
  private var thumbnail: some View {
    if let preview, let image = UIImage(contentsOfFile: preview.path(percentEncoded: false)) {
      Image(uiImage: image)
        .resizable()
        .scaledToFit()
        .clipShape(.rect(cornerRadius: 8))
        .frame(maxHeight: 360)
    } else {
      RoundedRectangle(cornerRadius: 8)
        .fill(.quaternary)
        .aspectRatio(4 / 3, contentMode: .fit)
        .overlay {
          if attachment.hasPreview {
            ProgressView()
          } else {
            Image(systemName: "photo").font(.largeTitle).foregroundStyle(.secondary)
          }
        }
    }
  }

  private var accessibilityText: String {
    let kind = attachment.isImage ? "Photo" : "File"
    return [kind, attachment.caption ?? attachment.name].joined(separator: ": ")
  }

  static func symbol(for mime: String) -> String {
    switch mime {
    case "application/pdf": "doc.richtext"
    case let text where text.hasPrefix("text/"): "doc.text"
    case let video where video.hasPrefix("video/"): "film"
    case let audio where audio.hasPrefix("audio/"): "waveform"
    default: "doc"
    }
  }
}

/// A sent file full screen: images zoom; anything else opens in Quick Look.
/// The share button covers Save Image (to Photos), AirDrop, Files and Messages.
struct AttachmentViewerScreen: View {
  let viewer: ClaudeChatFeature.AttachmentViewer
  @Environment(\.dismiss) private var dismiss

  var body: some View {
    NavigationStack {
      Group {
        if viewer.attachment.isImage, let image = UIImage(contentsOfFile: viewer.url.path(percentEncoded: false)) {
          ZoomableImage(image: image)
            .ignoresSafeArea(edges: .bottom)
        } else {
          QuickLookPreview(url: viewer.url)
            .ignoresSafeArea(edges: .bottom)
        }
      }
      .navigationTitle(viewer.attachment.caption ?? viewer.attachment.name)
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .topBarLeading) {
          Button("Done") { dismiss() }
            .help("Close the file")
            .accessibilityIdentifier("attachment-viewer-done")
        }
        ToolbarItem(placement: .topBarTrailing) {
          ShareLink(item: viewer.url) {
            Label("Share", systemImage: "square.and.arrow.up")
          }
          .help("Save to Photos, AirDrop or share the file")
        }
      }
    }
    .accessibilityIdentifier("attachment-viewer")
  }
}

/// Pinch to zoom, double-tap to toggle 2x.
private struct ZoomableImage: View {
  let image: UIImage
  @State private var scale: CGFloat = 1
  @GestureState private var pinch: CGFloat = 1

  var body: some View {
    ScrollView([.horizontal, .vertical]) {
      Image(uiImage: image)
        .resizable()
        .scaledToFit()
        .containerRelativeFrame([.horizontal, .vertical])
        .scaleEffect(scale * pinch)
        .gesture(
          MagnifyGesture()
            .updating($pinch) { value, state, _ in state = value.magnification }
            .onEnded { value in scale = min(max(scale * value.magnification, 1), 6) }
        )
        .onTapGesture(count: 2) {
          withAnimation(.snappy) { scale = scale > 1 ? 1 : 2 }
        }
        .accessibilityAddTraits(.isImage)
    }
    .scrollIndicators(.hidden)
  }
}

private struct QuickLookPreview: UIViewControllerRepresentable {
  let url: URL

  func makeUIViewController(context: Context) -> QLPreviewController {
    let controller = QLPreviewController()
    controller.dataSource = context.coordinator
    return controller
  }

  func updateUIViewController(_ controller: QLPreviewController, context: Context) {
    context.coordinator.url = url
    controller.reloadData()
  }

  func makeCoordinator() -> Coordinator { Coordinator(url: url) }

  @MainActor
  final class Coordinator: NSObject, QLPreviewControllerDataSource {
    var url: URL

    init(url: URL) { self.url = url }

    nonisolated deinit {}

    nonisolated func numberOfPreviewItems(in controller: QLPreviewController) -> Int { 1 }

    nonisolated func previewController(_ controller: QLPreviewController, previewItemAt index: Int) -> any QLPreviewItem {
      MainActor.assumeIsolated { url as NSURL }
    }
  }
}
