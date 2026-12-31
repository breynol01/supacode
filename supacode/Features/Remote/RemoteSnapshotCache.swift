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
  /// nil before the first build.
  static func staleReply() -> Data? {
    guard var snapshot = last.withLock({ $0 }) else { return nil }
    snapshot.staleSince = snapshot.generatedAt
    ActivityLog.capture(
      "remote_snapshot_served_stale",
      ["age_ms": String(Int(Date().timeIntervalSince(snapshot.generatedAt) * 1000))])
    return try? RemoteCoding.encoder().encode(snapshot)
  }

  /// Tests only.
  static func reset() {
    last.withLock { $0 = nil }
  }
}
