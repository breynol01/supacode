import AppKit
import ComposableArchitecture
import Foundation
import IdentifiedCollections
import Sharing
import WebKit

/// Fork (agent browser access): lets the agent in a worktree's terminal read
/// and drive that worktree's browser panes through `supacode browser …` and
/// `supacode mcp`. Design: `docs/design/agent-browser-access.md`.
///
/// The pure half: wire names, scope and target resolution, and gating. The CLI
/// links no shared module, so `BrowserCommand` mirrors the names by hand.
nonisolated enum BrowserAutomation {
  enum Query {
    static let panes = "browserPanes"
    static let info = "browserInfo"
    static let text = "browserText"
    static let snapshot = "browserSnapshot"
    static let navigate = "browserNavigate"
    static let screenshot = "browserScreenshot"
    static let evaluate = "browserEvaluate"

    static let all: Set<String> = [panes, info, text, snapshot, navigate, screenshot, evaluate]
  }

  enum Param {
    /// Percent-encoded worktree id; an explicit override of the caller's scope.
    static let worktreeID = "worktreeID"
    /// The caller's terminal surface; its worktree is the default scope.
    static let surfaceID = "surfaceID"
    /// The browser pane's content UUID, as printed by `browser list`.
    static let pane = "pane"
    static let url = "url"
    static let script = "script"
  }

  /// `defaults write app.supabit.supacode browserAutomationAllowEvaluate -bool true`.
  static let allowEvaluateKey = "browserAutomationAllowEvaluate"

  /// How long `navigate` waits for the page before answering anyway.
  static let navigationWait: Duration = .seconds(15)

  enum Failure: Error, Equatable {
    case missingScope
    case callerNotFound
    case worktreeNotFound(String)
    case noBrowserPane
    case ambiguousPane(count: Int)
    case paneNotFound(String)
    case notLoaded
    case invalidURL(String)
    case evaluateDisabled
    case unencodableResult
    case screenshotFailed

    var message: String {
      switch self {
      case .missingScope:
        "No worktree scope. Run inside a Supacode terminal or pass -w <worktree-id>."
      case .callerNotFound:
        "This terminal isn't part of an open Supacode worktree. Pass -w <worktree-id>."
      case .worktreeNotFound(let id):
        "Worktree not found or has no open tabs: \(id)"
      case .noBrowserPane:
        "No browser pane is open in this worktree. Open one with `supacode pane split --url <url>`."
      case .ambiguousPane(let count):
        "\(count) browser panes are open in this worktree. Pass -p <id> (see `supacode browser list`)."
      case .paneNotFound(let token):
        "No browser pane \(token) in this worktree (see `supacode browser list`)."
      case .notLoaded:
        "That browser pane isn't loaded yet. Select its worktree in Supacode once."
      case .invalidURL(let text):
        "Not a URL: \"\(text)\""
      case .evaluateDisabled:
        "JavaScript evaluation is off. Enable it with "
          + "`defaults write app.supabit.supacode \(allowEvaluateKey) -bool true`."
      case .unencodableResult:
        "The script's result can't be encoded as JSON."
      case .screenshotFailed:
        "Couldn't capture the page."
      }
    }
  }

  /// One browser tab in a layout.
  struct Target: Equatable {
    let contentID: ContentID
    let tabID: TabID
    let paneID: PaneID
    /// The selected tab of the focused pane.
    let isFocused: Bool
    /// The URL the layout last persisted; the live page may have moved on.
    let persistedURL: URL?
    let title: String
  }

  /// The layout a request may touch: the explicit worktree's, else the one
  /// holding the caller's terminal surface. Nothing outside it is reachable.
  static func scopedLayout(params: [String: String], layouts: [WorktreeID: PaneLayout]) throws -> PaneLayout {
    if let raw = params[Param.worktreeID], !raw.isEmpty {
      guard let layout = layouts[WorktreeID(raw.removingPercentEncoding ?? raw)] else {
        throw Failure.worktreeNotFound(raw)
      }
      return layout
    }
    guard let raw = params[Param.surfaceID], !raw.isEmpty else { throw Failure.missingScope }
    guard let uuid = UUID(uuidString: raw) else { throw Failure.callerNotFound }
    let surface = ContentID(rawValue: uuid)
    guard let layout = layouts.values.first(where: { $0.tab(containingContent: surface) != nil }) else {
      throw Failure.callerNotFound
    }
    return layout
  }

  static func targets(in layout: PaneLayout) -> [Target] {
    layout.panes.flatMap { pane in
      pane.tabs.compactMap { tab -> Target? in
        guard case .browser(let state) = tab.content.state else { return nil }
        return Target(
          contentID: tab.content.id,
          tabID: tab.id,
          paneID: pane.id,
          isFocused: pane.id == layout.focusedPaneID && pane.selectedTabID == tab.id,
          persistedURL: state.url,
          title: tab.customTitle ?? tab.title
        )
      }
    }
  }

  /// The pane a request acts on: `token` (a browser content UUID in this
  /// layout), else the layout's only browser.
  static func target(token: String?, in layout: PaneLayout) throws -> Target {
    let all = targets(in: layout)
    if let token, !token.isEmpty {
      guard let uuid = UUID(uuidString: token),
        let match = all.first(where: { $0.contentID.rawValue == uuid })
      else { throw Failure.paneNotFound(token) }
      return match
    }
    guard let first = all.first else { throw Failure.noBrowserPane }
    guard all.count == 1 else { throw Failure.ambiguousPane(count: all.count) }
    return first
  }

  static func authorize(_ query: String, evaluateAllowed: Bool) throws {
    if query == Query.evaluate, !evaluateAllowed { throw Failure.evaluateDisabled }
  }

  static func navigationURL(_ text: String?) throws -> URL {
    guard let url = BrowserURL.resolve(text ?? "") else { throw Failure.invalidURL(text ?? "") }
    return url
  }

  /// PNG bytes for a page snapshot. A WKWebView snapshot isn't backed by a
  /// bitmap rep, so `tiffRepresentation` can come back nil; render through its
  /// CGImage first and fall back to the TIFF path.
  static func pngData(from image: NSImage) -> Data? {
    if let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil) {
      let rep = NSBitmapImageRep(cgImage: cgImage)
      rep.size = image.size
      if let png = rep.representation(using: .png, properties: [:]) { return png }
    }
    guard let tiff = image.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff) else { return nil }
    return rep.representation(using: .png, properties: [:])
  }

  /// A script result as JSON text; `undefined` and `null` both become `null`.
  static func encodeResult(_ value: Any?) throws -> String {
    guard let value else { return "null" }
    guard JSONSerialization.isValidJSONObject([value]),
      let data = try? JSONSerialization.data(
        withJSONObject: value, options: [.fragmentsAllowed, .sortedKeys, .withoutEscapingSlashes]),
      let text = String(bytes: data, encoding: .utf8)
    else { throw Failure.unencodableResult }
    return text
  }

  static let textScript = """
    return document.body ? document.body.innerText : "";
    """

  /// A compact outline of what a reader could act on: headings, links,
  /// buttons, form fields and ARIA-labelled elements, in document order.
  static let snapshotScript = """
    const selector = "h1,h2,h3,h4,h5,h6,a[href],button,input,select,textarea,summary,img[alt],[role],[aria-label]";
    const clean = (value) => (value || "").replace(/\\s+/g, " ").trim().slice(0, 160);
    const lines = [];
    for (const element of document.querySelectorAll(selector)) {
      if (lines.length >= 1500) { lines.push("… (truncated)"); break; }
      if (element.getClientRects().length === 0) continue;
      const tag = element.tagName.toLowerCase();
      const role = element.getAttribute("role") || (tag === "a" ? "link" : tag);
      if (role === "presentation" || role === "none") continue;
      const type = tag === "input" ? element.type : "";
      if (type === "hidden") continue;
      const name = clean(
        element.getAttribute("aria-label") || element.alt
          || (/^(input|select|textarea)$/.test(tag)
            ? (element.labels && element.labels[0] && element.labels[0].innerText)
              || element.placeholder || element.name
            : element.innerText));
      const parts = ["- " + role];
      if (type) parts.push("(" + type + ")");
      if (name) parts.push(JSON.stringify(name));
      if (tag === "a") parts.push("-> " + element.href);
      if (/^(input|select|textarea)$/.test(tag) && type !== "password" && element.value) {
        parts.push("value=" + JSON.stringify(clean(element.value)));
      }
      if (element.disabled) parts.push("[disabled]");
      if (element.id) parts.push("#" + element.id);
      lines.push(parts.join(" "));
    }
    return lines.join("\\n");
    """
}

/// The socket side: resolves the caller's scope and target, then performs the
/// request on the pane's web view. Reads state directly, like the other
/// `handleQuery` resources.
@MainActor
enum BrowserQueryHandler {
  static func handles(_ resource: String) -> Bool {
    BrowserAutomation.Query.all.contains(resource)
  }

  static func handle(
    resource: String,
    params: [String: String],
    clientFD: Int32,
    terminalManager: WorktreeTerminalManager,
    store: StoreOf<AppFeature>
  ) {
    var layouts: [WorktreeID: PaneLayout] = [:]
    for repository in store.repositories.repositories {
      for worktree in repository.worktrees {
        layouts[worktree.id] = terminalManager.layoutState(for: worktree.id)?.layout
      }
    }
    @Shared(.appStorage(BrowserAutomation.allowEvaluateKey)) var evaluateAllowed = false
    do {
      try BrowserAutomation.authorize(resource, evaluateAllowed: evaluateAllowed)
      let layout = try BrowserAutomation.scopedLayout(params: params, layouts: layouts)
      if resource == BrowserAutomation.Query.panes {
        let rows = BrowserAutomation.targets(in: layout).map { info(for: $0, webView: webView(for: $0)) }
        AgentHookSocketServer.sendQueryResponse(clientFD: clientFD, data: rows)
        return
      }
      let target = try BrowserAutomation.target(token: params[BrowserAutomation.Param.pane], in: layout)
      guard let webView = webView(for: target) else { throw BrowserAutomation.Failure.notLoaded }
      var destination: URL?
      if resource == BrowserAutomation.Query.navigate {
        destination = try BrowserAutomation.navigationURL(params[BrowserAutomation.Param.url])
      }
      Task { [destination] in
        do {
          let payload = try await perform(
            resource, on: webView, target: target, destination: destination,
            script: params[BrowserAutomation.Param.script] ?? "")
          reply(clientFD, payload)
        } catch {
          fail(clientFD, error)
        }
      }
    } catch {
      fail(clientFD, error)
    }
  }

  private static func webView(for target: BrowserAutomation.Target) -> WKWebView? {
    (ContentRuntime.liveValue.content(for: target.contentID) as? BrowserContent)?.automationWebView
  }

  private static func info(for target: BrowserAutomation.Target, webView: WKWebView?) -> [String: String] {
    let url = webView?.url ?? target.persistedURL
    let liveTitle = webView?.title ?? ""
    var row: [String: String] = [
      "id": target.contentID.rawValue.uuidString,
      "tabID": target.tabID.rawValue.uuidString,
      "paneID": target.paneID.rawValue.uuidString,
      "url": url?.absoluteString ?? "",
      "title": liveTitle.isEmpty ? target.title : liveTitle,
    ]
    if webView?.isLoading == true { row["loading"] = "1" }
    if target.isFocused { row["focused"] = "1" }
    return row
  }

  private static func perform(
    _ resource: String,
    on webView: WKWebView,
    target: BrowserAutomation.Target,
    destination: URL?,
    script: String
  ) async throws -> [String: String] {
    switch resource {
    case BrowserAutomation.Query.text:
      let text = try await webView.callAsyncJavaScript(
        BrowserAutomation.textScript, arguments: [:], in: nil, contentWorld: .defaultClient)
      var payload = info(for: target, webView: webView)
      payload["text"] = text as? String ?? ""
      return payload

    case BrowserAutomation.Query.snapshot:
      let outline = try await webView.callAsyncJavaScript(
        BrowserAutomation.snapshotScript, arguments: [:], in: nil, contentWorld: .defaultClient)
      var payload = info(for: target, webView: webView)
      payload["snapshot"] = outline as? String ?? ""
      return payload

    case BrowserAutomation.Query.navigate:
      if let destination {
        webView.load(URLRequest(url: destination))
        await waitForLoad(webView)
      }
      return info(for: target, webView: webView)

    case BrowserAutomation.Query.screenshot:
      let image = try await webView.takeSnapshot(configuration: nil)
      guard let png = BrowserAutomation.pngData(from: image)
      else { throw BrowserAutomation.Failure.screenshotFailed }
      var payload = info(for: target, webView: webView)
      payload["png"] = png.base64EncodedString()
      return payload

    case BrowserAutomation.Query.evaluate:
      // The script is an async function body in the page's own world, so it
      // sees the page's globals and isn't subject to the page's `eval` CSP.
      let value = try await webView.callAsyncJavaScript(script, arguments: [:], in: nil, contentWorld: .page)
      var payload = info(for: target, webView: webView)
      payload["result"] = try BrowserAutomation.encodeResult(value)
      return payload

    default:
      return info(for: target, webView: webView)
    }
  }

  /// Returns once the page finished loading, or after `navigationWait`.
  private static func waitForLoad(_ webView: WKWebView) async {
    let clock = ContinuousClock()
    let deadline = clock.now.advanced(by: BrowserAutomation.navigationWait)
    repeat {
      try? await Task.sleep(for: .milliseconds(100))
    } while webView.isLoading && clock.now < deadline && !Task.isCancelled
  }

  private static func reply(_ clientFD: Int32, _ payload: [String: String]) {
    guard let data = try? JSONSerialization.data(withJSONObject: payload) else {
      AgentHookSocketServer.sendCommandResponse(
        clientFD: clientFD, ok: false, error: "Failed to encode browser response.")
      return
    }
    AgentHookSocketServer.sendJSONResponse(clientFD: clientFD, payload: data)
  }

  private static func fail(_ clientFD: Int32, _ error: any Error) {
    let message = (error as? BrowserAutomation.Failure)?.message ?? error.localizedDescription
    AgentHookSocketServer.sendCommandResponse(clientFD: clientFD, ok: false, error: message)
  }
}
