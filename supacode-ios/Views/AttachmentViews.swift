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
  /// Trailing for a file this side sent (fork: remote upload).
  var alignment: Alignment = .leading
  var identifier = "attachment-card"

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
          } else if attachment.bytes > 0 {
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
    .frame(maxWidth: .infinity, alignment: alignment)
    .accessibilityLabel(accessibilityText)
    .accessibilityHint("Opens the file full screen.")
    .accessibilityIdentifier(identifier)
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

/// Pinch to zoom (up to 6x), pan when zoomed, double-tap to toggle 2.5x.
/// A UIScrollView does the zooming: a SwiftUI MagnifyGesture inside a
/// ScrollView lost the pinch to the scroll view's own recognizers on device.
private struct ZoomableImage: UIViewRepresentable {
  let image: UIImage

  func makeUIView(context: Context) -> UIScrollView {
    let scrollView = LayoutReportingScrollView()
    scrollView.onLayout = { [weak coordinator = context.coordinator] view in coordinator?.layout(view) }
    scrollView.delegate = context.coordinator
    scrollView.minimumZoomScale = 1
    scrollView.maximumZoomScale = 6
    scrollView.bouncesZoom = true
    scrollView.showsHorizontalScrollIndicator = false
    scrollView.showsVerticalScrollIndicator = false
    scrollView.contentInsetAdjustmentBehavior = .never
    let imageView = UIImageView(image: image)
    imageView.contentMode = .scaleAspectFit
    imageView.isUserInteractionEnabled = true
    imageView.isAccessibilityElement = true
    imageView.accessibilityTraits = .image
    imageView.accessibilityIdentifier = "attachment-zoomable-image"
    scrollView.addSubview(imageView)
    context.coordinator.imageView = imageView
    let doubleTap = UITapGestureRecognizer(
      target: context.coordinator, action: #selector(Coordinator.doubleTapped(_:)))
    doubleTap.numberOfTapsRequired = 2
    scrollView.addGestureRecognizer(doubleTap)
    return scrollView
  }

  func updateUIView(_ scrollView: UIScrollView, context: Context) {
    context.coordinator.imageView?.image = image
    context.coordinator.layout(scrollView)
  }

  func makeCoordinator() -> Coordinator { Coordinator() }

  @MainActor
  final class Coordinator: NSObject, UIScrollViewDelegate {
    weak var imageView: UIImageView?
    private var laidOutSize: CGSize = .zero

    nonisolated deinit {}

    /// Fits the image to the visible area at 1x; reruns when the size changes
    /// (first layout, rotation).
    func layout(_ scrollView: UIScrollView) {
      guard let imageView, scrollView.bounds.size != .zero, scrollView.bounds.size != laidOutSize else { return }
      laidOutSize = scrollView.bounds.size
      scrollView.zoomScale = 1
      imageView.frame = CGRect(origin: .zero, size: scrollView.bounds.size)
      scrollView.contentSize = scrollView.bounds.size
    }

    nonisolated func viewForZooming(in scrollView: UIScrollView) -> UIView? {
      MainActor.assumeIsolated { imageView }
    }

    @objc func doubleTapped(_ recognizer: UITapGestureRecognizer) {
      guard let scrollView = recognizer.view as? UIScrollView, let imageView else { return }
      if scrollView.zoomScale > 1 {
        scrollView.setZoomScale(1, animated: true)
      } else {
        let point = recognizer.location(in: imageView)
        let scale: CGFloat = 2.5
        let size = CGSize(width: scrollView.bounds.width / scale, height: scrollView.bounds.height / scale)
        scrollView.zoom(
          to: CGRect(x: point.x - size.width / 2, y: point.y - size.height / 2, width: size.width, height: size.height),
          animated: true)
      }
    }
  }
}

/// Tells the zoom coordinator when its size is known or changes.
private final class LayoutReportingScrollView: UIScrollView {
  var onLayout: ((UIScrollView) -> Void)?

  nonisolated deinit {}

  override func layoutSubviews() {
    super.layoutSubviews()
    onLayout?(self)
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
