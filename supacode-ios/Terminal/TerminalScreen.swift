import SwiftTerm
import SwiftUI
import UIKit

/// Full-screen live terminal for one Mac tab.
struct TerminalScreen: View {
  @State private var session: TerminalSession
  @Environment(\.dismiss) private var dismiss
  @Environment(\.scenePhase) private var scenePhase

  init(config: HostConfig, surfaceID: String, title: String) {
    _session = State(initialValue: TerminalSession(config: config, surfaceID: surfaceID, title: title))
  }

  var body: some View {
    NavigationStack {
      TerminalViewRepresentable(session: session)
        .ignoresSafeArea(.container, edges: .bottom)
        .overlay { statusOverlay }
        .navigationTitle(session.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
          ToolbarItem(placement: .cancellationAction) {
            Button("Done") {
              session.stop()
              dismiss()
            }
            .help("Detach from the session. It keeps running on the Mac.")
          }
          ToolbarItem(placement: .primaryAction) {
            if case .ended = session.phase {
              Button("Reconnect", systemImage: "arrow.clockwise") { session.start() }
                .help("Attach to the session again")
            }
          }
        }
    }
    .onAppear { session.start() }
    .onDisappear { session.stop() }
    .onChange(of: scenePhase) { _, phase in
      // iOS suspends sockets in the background; reattach on return. zmx keeps
      // the session alive, so nothing on the Mac is lost.
      if phase == .active, case .ended = session.phase { session.start() }
    }
  }

  @ViewBuilder
  private var statusOverlay: some View {
    switch session.phase {
    case .idle, .connecting:
      ProgressView("Attaching…")
        .padding()
        .background(.regularMaterial, in: .rect(cornerRadius: 12))
    case .ended(let message):
      ContentUnavailableView {
        Label("Detached", systemImage: "bolt.horizontal.circle")
      } description: {
        Text(message ?? "The connection to the Mac ended. The session is still running there.")
      } actions: {
        Button("Reconnect") { session.start() }
          .buttonStyle(.borderedProminent)
      }
      .background(.regularMaterial)
    case .attached:
      EmptyView()
    }
  }
}

/// Hosts SwiftTerm's `TerminalView`, which ships its own Esc / Ctrl / Tab /
/// arrow key accessory bar and handles hardware keyboards on iPad.
struct TerminalViewRepresentable: UIViewRepresentable {
  let session: TerminalSession

  func makeCoordinator() -> Coordinator {
    Coordinator(session: session)
  }

  func makeUIView(context: Context) -> TerminalView {
    let view = TerminalView(frame: .zero)
    view.terminalDelegate = context.coordinator
    view.font = UIFont.monospacedSystemFont(
      ofSize: UIFont.preferredFont(forTextStyle: .footnote).pointSize, weight: .regular)
    view.nativeBackgroundColor = .systemBackground
    view.nativeForegroundColor = .label
    session.terminalView = view
    DispatchQueue.main.async { _ = view.becomeFirstResponder() }
    return view
  }

  func updateUIView(_ uiView: TerminalView, context: Context) {}

  @MainActor
  final class Coordinator: NSObject, TerminalViewDelegate {
    let session: TerminalSession

    init(session: TerminalSession) {
      self.session = session
    }

    func send(source: TerminalView, data: ArraySlice<UInt8>) {
      session.send(data)
    }

    func sizeChanged(source: TerminalView, newCols: Int, newRows: Int) {
      session.resize(cols: newCols, rows: newRows)
    }

    func setTerminalTitle(source: TerminalView, title: String) {
      session.updateTitle(title)
    }

    func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}
    func scrolled(source: TerminalView, position: Double) {}
    func rangeChanged(source: TerminalView, startY: Int, endY: Int) {}

    func requestOpenLink(source: TerminalView, request: TerminalLinkRequest) {
      guard let url = URL(string: request.link), ["http", "https"].contains(url.scheme?.lowercased() ?? "") else {
        return
      }
      UIApplication.shared.open(url)
    }

    func clipboardCopy(source: TerminalView, content: Data) {
      UIPasteboard.general.string = String(decoding: content, as: UTF8.self)
    }
  }
}
