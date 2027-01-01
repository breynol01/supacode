import SupacodeRemoteKit
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// Fork (remote upload): "Share → Supacode Remote". Asks which worktree and
/// Claude tab, copies the shared items into the App Group's inbox, and opens
/// the app, which shows that chat with the items ready to send.
///
/// The extension has no SSH connection: the tab list is the one the app saved
/// after its last snapshot, and the upload happens in the app.
@MainActor
final class ShareViewController: UIViewController {
  private let model = ShareModel()

  nonisolated deinit {}

  override func viewDidLoad() {
    super.viewDidLoad()
    model.targets = RemoteShareInbox.appGroup()?.readTargets() ?? []
    model.onCancel = { [weak self] in
      self?.extensionContext?.cancelRequest(withError: CocoaError(.userCancelled))
    }
    model.onPick = { [weak self] target in
      Task { await self?.save(for: target) }
    }
    let host = UIHostingController(rootView: SharePickerView(model: model))
    addChild(host)
    host.view.frame = view.bounds
    host.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
    view.addSubview(host.view)
    host.didMove(toParent: self)
  }

  private func save(for target: RemoteShareTarget) async {
    guard !model.isSaving else { return }
    guard let inbox = RemoteShareInbox.appGroup() else {
      model.error = "This build has no App Group, so it can't hand files to Supacode Remote."
      return
    }
    model.isSaving = true
    model.error = nil
    let id = UUID().uuidString
    let folder = inbox.directory(forShare: id)
    let providers = (extensionContext?.inputItems ?? [])
      .compactMap { $0 as? NSExtensionItem }
      .flatMap { $0.attachments ?? [] }
    var files: [String] = []
    var texts: [String] = []
    for provider in providers {
      switch await SharedItemLoader.load(provider, into: folder, taken: files) {
      case .file(let name): files.append(name)
      case .text(let text): texts.append(text)
      case nil: break
      }
    }
    guard !files.isEmpty || !texts.isEmpty else {
      inbox.remove(id)
      model.isSaving = false
      model.error = "Nothing here can be sent to Claude Code."
      return
    }
    let share = RemoteSharedItems(
      id: id, surfaceID: target.surfaceID, worktreeID: target.worktreeID,
      text: texts.isEmpty ? nil : texts.joined(separator: "\n"), files: files, createdAt: Date())
    do {
      try inbox.save(share)
    } catch {
      inbox.remove(id)
      model.isSaving = false
      model.error = "Couldn't save the shared items: \(error.localizedDescription)"
      return
    }
    openApp()
    extensionContext?.completeRequest(returningItems: nil)
  }

  /// Extensions have no `UIApplication.shared`; the one hosting this view is
  /// up the responder chain. If it isn't, the items wait in the inbox and
  /// show the next time the app is opened.
  private func openApp() {
    guard let url = URL(string: RemoteShareInbox.openURL) else { return }
    var responder: UIResponder? = self
    while let current = responder {
      if let application = current as? UIApplication {
        // Called through the runtime: the method is marked unavailable to
        // extension code at compile time.
        let selector = NSSelectorFromString("openURL:options:completionHandler:")
        guard application.responds(to: selector), let method = application.method(for: selector) else { return }
        typealias Open = @convention(c) (AnyObject, Selector, NSURL, NSDictionary, AnyObject?) -> Void
        unsafeBitCast(method, to: Open.self)(application, selector, url as NSURL, NSDictionary(), nil)
        return
      }
      responder = current.next
    }
  }
}

@MainActor
@Observable
final class ShareModel {
  var targets: [RemoteShareTarget] = []
  var isSaving = false
  var error: String?
  @ObservationIgnored var onPick: @MainActor (RemoteShareTarget) -> Void = { _ in }
  @ObservationIgnored var onCancel: @MainActor () -> Void = {}

  nonisolated deinit {}

  /// Tabs under their worktree, in the Mac's order.
  var groups: [(worktreeID: String, name: String, targets: [RemoteShareTarget])] {
    var groups: [(worktreeID: String, name: String, targets: [RemoteShareTarget])] = []
    for target in targets {
      if let index = groups.firstIndex(where: { $0.worktreeID == target.worktreeID }) {
        groups[index].targets.append(target)
      } else {
        groups.append((target.worktreeID, target.worktreeName, [target]))
      }
    }
    return groups
  }
}

struct SharePickerView: View {
  let model: ShareModel

  var body: some View {
    NavigationStack {
      Group {
        if model.targets.isEmpty {
          ContentUnavailableView(
            "No Claude Tabs",
            systemImage: "bubble.left.and.exclamationmark.bubble.right",
            description: Text("Open Supacode Remote and connect to your Mac, then share again.")
          )
        } else {
          List {
            ForEach(model.groups, id: \.worktreeID) { group in
              Section(group.name) {
                ForEach(group.targets) { target in
                  Button {
                    model.onPick(target)
                  } label: {
                    Label(target.tabTitle, systemImage: "bubble.left")
                  }
                  .help("Send to this Claude tab")
                  .accessibilityIdentifier("share-target-\(target.surfaceID)")
                }
              }
            }
            if let error = model.error {
              Section {
                Text(error).foregroundStyle(.red)
              }
            }
          }
          .disabled(model.isSaving)
          .overlay {
            if model.isSaving { ProgressView("Copying…") }
          }
        }
      }
      .navigationTitle("Send to Claude")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button("Cancel") { model.onCancel() }
            .help("Close without sending")
        }
      }
    }
  }
}

/// Turns one shared item into a file in the share's folder, or into text.
enum SharedItemLoader {
  enum Loaded: Sendable {
    case file(String)
    case text(String)
  }

  private enum Plan {
    case file(typeIdentifier: String)
    case url
    case text
  }

  /// A file from Files or Photos, a PDF or an image is copied; a web link or
  /// selected text goes in the draft.
  private static func plan(for provider: NSItemProvider) -> Plan? {
    let identifiers = provider.registeredTypeIdentifiers
    let types = identifiers.compactMap { UTType($0) }
    let isFile = types.contains { $0.conforms(to: .fileURL) }
    let content = types.first { type in
      if type.conforms(to: .url) { return false }
      return isFile || !type.conforms(to: .text)
    }
    if let content { return .file(typeIdentifier: content.identifier) }
    if isFile { return .file(typeIdentifier: UTType.fileURL.identifier) }
    if types.contains(where: { $0.conforms(to: .url) }) { return .url }
    if types.contains(where: { $0.conforms(to: .text) }) { return .text }
    return identifiers.first.map { .file(typeIdentifier: $0) }
  }

  static func load(_ provider: NSItemProvider, into folder: URL, taken: [String]) async -> Loaded? {
    switch plan(for: provider) {
    case .file(let typeIdentifier):
      let suggested = provider.suggestedName
      return await withCheckedContinuation { continuation in
        // The file is only readable inside this callback, so it is copied here.
        _ = provider.loadFileRepresentation(forTypeIdentifier: typeIdentifier) { url, _ in
          let name = url.flatMap { copy($0, suggestedName: suggested, into: folder, taken: taken) }
          continuation.resume(returning: name.map(Loaded.file))
        }
      }
    case .url:
      return await withCheckedContinuation { continuation in
        _ = provider.loadObject(ofClass: URL.self) { url, _ in
          continuation.resume(returning: url.map { .text($0.absoluteString) })
        }
      }
    case .text:
      return await withCheckedContinuation { continuation in
        _ = provider.loadObject(ofClass: String.self) { text, _ in
          continuation.resume(returning: text.map(Loaded.text))
        }
      }
    case nil:
      return nil
    }
  }

  /// Copies into the share's folder under a name safe on the Mac and not used
  /// by an earlier item; returns that name.
  private static func copy(_ url: URL, suggestedName: String?, into folder: URL, taken: [String]) -> String? {
    var name = url.lastPathComponent
    if let suggestedName, !suggestedName.isEmpty {
      let ext = url.pathExtension
      let lacksExtension = (suggestedName as NSString).pathExtension.isEmpty && !ext.isEmpty
      name = lacksExtension ? "\(suggestedName).\(ext)" : suggestedName
    }
    name = RemoteUpload.safeName(name)
    if taken.contains(name) { name = RemoteUpload.safeName("\(taken.count + 1)-\(name)") }
    let manager = FileManager.default
    do {
      try manager.createDirectory(at: folder, withIntermediateDirectories: true)
      try manager.copyItem(at: url, to: folder.appending(path: name, directoryHint: .notDirectory))
      return name
    } catch {
      return nil
    }
  }
}
