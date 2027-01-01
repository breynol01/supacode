import Foundation
import SupacodeRemoteKit
import SupacodeSettingsShared
import Synchronization

/// Fork (remote hardening): the last snapshot `RemoteQueryHandler` built, kept
/// off the main actor so the socket can answer a poll while the main thread is
/// stuck (#101). The phone then shows the data with a "Mac app busy" banner
/// instead of a connection error.
nonisolated enum RemoteSnapshotCache {
  private static let last = Mutex<RemoteSnapshot?>(nil)

  static func store(_ snapshot: RemoteSnapshot) {
    let first = last.withLock { cached in
      defer { cached = snapshot }
      return cached == nil
    }
    if first {
      SocketReplyRegistry.setFallback(for: RemoteProtocol.Query.snapshot) { staleReply() }
    }
  }

  /// The cached snapshot marked stale, encoded as the query's `data` payload;
  /// nil before the first build. Logs nothing: the registry logs the reply's
  /// report only when this answer is the one sent (#140).
  static func staleReply(now: Date = Date()) -> SocketReplyRegistry.FallbackReply? {
    guard var snapshot = last.withLock({ $0 }) else { return nil }
    snapshot.staleSince = snapshot.generatedAt
    guard let payload = try? RemoteCoding.encoder().encode(snapshot) else { return nil }
    return SocketReplyRegistry.FallbackReply(
      payload: payload,
      report: SocketReplyRegistry.Report(
        event: "remote_snapshot_served_stale",
        properties: ["age_ms": String(Int(now.timeIntervalSince(snapshot.generatedAt) * 1000))]))
  }

  /// Tests only.
  static func reset() {
    last.withLock { $0 = nil }
  }
}
