import AppIntents
import SupacodeRemoteKit
import SwiftUI
import WidgetKit

/// Fork (remote widget): the sessions that need you, on the Home Screen.
@main
struct SupacodeRemoteWidgets: WidgetBundle {
  var body: some Widget { SessionsWidget() }
}

struct SessionsWidget: Widget {
  static var families: [WidgetFamily] {
    var families: [WidgetFamily] = [.systemMedium, .systemLarge, .systemExtraLarge]
    if #available(iOS 27.0, *) { families.append(.systemExtraLargePortrait) }
    return families
  }

  var body: some WidgetConfiguration {
    StaticConfiguration(kind: WidgetLoader.kind, provider: SessionsProvider()) { entry in
      SessionsWidgetView(entry: entry)
    }
    .configurationDisplayName("Sessions")
    .description("Agents that need you, are working, or are pinned.")
    .supportedFamilies(Self.families)
    .pushHandler(SessionsPushHandler.self)
  }
}

/// The ↻ button. WidgetKit reloads the timeline after any widget intent, and
/// one started by a tap doesn't count against the refresh budget.
struct RefreshSessionsIntent: AppIntent {
  static let title: LocalizedStringResource = "Refresh Sessions"
  static let isDiscoverable = false

  func perform() async throws -> some IntentResult {
    if let store = RemoteWidgetStore.appGroup() {
      var taps = store.read(WidgetRefreshTaps.self, from: .taps) ?? WidgetRefreshTaps()
      taps.tap(at: Date())
      _ = try? store.write(taps, to: .taps)
    }
    return .result()
  }
}

struct SessionsPushHandler: WidgetPushHandler {
  /// The next load registers the token with the Mac (see `WidgetFetcher`).
  func pushTokenDidChange(_ pushInfo: WidgetPushInfo, widgets: [WidgetInfo]) {
    guard !widgets.isEmpty else { return }
    WidgetCenter.shared.reloadTimelines(ofKind: WidgetLoader.kind)
  }
}

struct SessionsEntry: TimelineEntry {
  var date: Date
  var content: WidgetContent
  /// Taps on ↻ so far; the arrow spins when it changes.
  var taps = 0
}

struct SessionsProvider: TimelineProvider {
  func placeholder(in context: Context) -> SessionsEntry {
    SessionsEntry(date: .now, content: .sample)
  }

  func getSnapshot(in context: Context, completion: @escaping @Sendable (SessionsEntry) -> Void) {
    let cached = RemoteWidgetStore.appGroup()?.read(WidgetCache.self, from: .summary)?.summary
    // The gallery shows examples until there is something of the user's own.
    let content = cached.map { WidgetContent(summary: $0, status: .live) } ?? .sample
    completion(SessionsEntry(date: .now, content: content))
  }

  func getTimeline(in context: Context, completion: @escaping @Sendable (Timeline<SessionsEntry>) -> Void) {
    Task {
      let content = await WidgetFetcher.load()
      let now = Date()
      let taps = RemoteWidgetStore.appGroup()?.read(WidgetRefreshTaps.self, from: .taps)?.count ?? 0
      completion(
        Timeline(
          entries: content.redrawTimes(from: now).map { SessionsEntry(date: $0, content: content, taps: taps) },
          policy: .after(content.nextRefresh(after: now))))
    }
  }
}

extension WidgetContent {
  static var sample: WidgetContent {
    let now = Date()
    let rows: [WidgetSummary.Row] = [
      .init(
        worktreeID: "1", surfaceID: "1", title: "checkout-flow", repositoryName: "storefront", state: .waiting,
        since: now - 240, contextPercent: 41, pullRequest: "#128", unreadCount: 1),
      .init(
        worktreeID: "2", surfaceID: "2", title: "fix-billing", repositoryName: "api", state: .error,
        since: now - 720, contextPercent: 88),
      .init(
        worktreeID: "3", surfaceID: "3", title: "search-index", repositoryName: "api", state: .working,
        since: now - 60, contextPercent: 62, pullRequest: "#131"),
      .init(worktreeID: "4", surfaceID: nil, title: "backlog", repositoryName: "docs", state: .idle, isPinned: true),
    ]
    return WidgetContent(summary: WidgetSummary(hostName: "Mac", updatedAt: now, rows: rows), status: .live)
  }
}
