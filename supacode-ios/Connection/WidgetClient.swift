import Dependencies
import Foundation
import SupacodeRemoteKit
import WidgetKit

/// Fork (remote widget): the app's side of the Home Screen widget.
struct WidgetClient: Sendable {
  /// Caches what the app just polled; redraws the widget if the rows changed.
  var save: @Sendable (_ summary: WidgetSummary) async -> Void
  /// Lets the widget reach the Mac the app is set up for, and drops what
  /// belonged to the one before.
  var hostChanged: @Sendable (_ host: HostConfig) async -> Void
}

extension WidgetClient {
  private static let lastLoggedKey = "widgetFetchLastLogged"

  /// Copies the widget's own fetch log into the app's diagnostics, which reach
  /// the Mac; nothing outside the App Group can read it otherwise.
  static func logFetches() {
    guard let store = RemoteWidgetStore.appGroup() else { return }
    let defaults = UserDefaults.standard
    let records = WidgetFetchRecord.recorded(after: defaults.object(forKey: lastLoggedKey) as? Date, in: store)
    for record in records {
      DiagnosticsStore.log("widget", record.logLine, level: record.error == nil ? .info : .warning)
    }
    if let last = records.last { defaults.set(last.startedAt, forKey: lastLoggedKey) }
  }
}

extension WidgetClient: DependencyKey {
  static let liveValue = WidgetClient(
    save: { summary in
      guard let store = RemoteWidgetStore.appGroup() else { return }
      let previous = store.read(WidgetCache.self, from: .summary)
      _ = try? store.write(WidgetCache(summary: summary, savedAt: Date()), to: .summary)
      guard !summary.showsSame(as: previous?.summary) else { return }
      WidgetCenter.shared.reloadTimelines(ofKind: WidgetLoader.kind)
    },
    hostChanged: { host in
      guard let store = RemoteWidgetStore.appGroup() else { return }
      let changed = (try? store.write(host, to: .host)) ?? false
      guard changed else { return }
      store.remove(.summary)
      store.remove(.projects)  // Fork (remote voice): they belonged to the other Mac.
      WidgetCenter.shared.reloadTimelines(ofKind: WidgetLoader.kind)
    }
  )

  static let testValue = WidgetClient(save: { _ in }, hostChanged: { _ in })
}

extension DependencyValues {
  var widgetClient: WidgetClient {
    get { self[WidgetClient.self] }
    set { self[WidgetClient.self] = newValue }
  }
}
