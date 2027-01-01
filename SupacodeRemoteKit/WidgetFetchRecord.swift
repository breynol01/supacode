import Foundation

/// Fork (remote widget): one fetch, kept in the App Group so a slow or killed
/// widget can be explained. The app copies new ones into its diagnostics.
public struct WidgetFetchRecord: Codable, Equatable, Sendable {
  public var startedAt: Date
  public var milliseconds = 0
  /// Memory before the fetch, and the peak once connected and once decoded.
  /// iOS kills a widget that goes over its limit, without a word.
  public var startMegabytes: Double?
  public var fetchedMegabytes: Double?
  public var peakMegabytes: Double = 0
  public var host: String?
  public var error: String?
  /// Someone tapped ↻, rather than a push or the schedule.
  public var isTap: Bool?

  static let maxRecords = 40

  public init(startedAt: Date) {
    self.startedAt = startedAt
  }

  public static func append(_ record: WidgetFetchRecord, to store: RemoteWidgetStore) {
    let earlier = store.read([WidgetFetchRecord].self, from: .fetchLog) ?? []
    _ = try? store.write(Array((earlier + [record]).suffix(maxRecords)), to: .fetchLog)
  }

  /// Those the app hasn't copied yet, oldest first.
  public static func recorded(after date: Date?, in store: RemoteWidgetStore) -> [WidgetFetchRecord] {
    let all = store.read([WidgetFetchRecord].self, from: .fetchLog) ?? []
    guard let date else { return all }
    return all.filter { $0.startedAt > date }
  }

  public var logLine: String {
    let memory = [startMegabytes, fetchedMegabytes, peakMegabytes]
      .map { $0.map { String(Int($0.rounded())) } ?? "?" }.joined(separator: "/")
    let result = error.map { "failed: \($0)" } ?? "ok via \(host ?? "?")"
    return "\(isTap == true ? "tapped " : "")fetch at \(startedAt.formatted(.iso8601)) \(result) in \(milliseconds) ms, "
      + "start/fetched/peak \(memory) MB"
  }
}
