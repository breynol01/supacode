import Dependencies
import Foundation
import SupacodeRemoteKit

/// What the reducers need from the Mac. Live calls go through
/// `RemoteConnection.shared`; tests substitute closures.
struct RemoteClient: Sendable {
  var snapshot: @Sendable (HostConfig) async throws -> RemoteSnapshot
  /// Runs a command line and returns trimmed stdout (e.g. a created ID).
  var run: @Sendable (_ command: String, HostConfig) async throws -> String
  var disconnect: @Sendable () async -> Void
  /// Fork (remote hardening): `true` when the app leaves the foreground, so
  /// nothing redials the connection it is about to close; `false` on return
  /// (#150). Synchronous: the first command after returning must find it clear.
  var setDialsSuspended: @Sendable (Bool) -> Void = { _ in }
  /// `run` for work iOS started the app in the background to do (a
  /// notification button, a Siri request): may dial while dials are suspended.
  var runInBackground: @Sendable (_ command: String, HostConfig) async throws -> String = { _, _ in "" }
  /// `snapshot` for the same callers.
  var snapshotInBackground: @Sendable (HostConfig) async throws -> RemoteSnapshot = { _ in
    throw RemoteConnectionError.notConfigured
  }
  /// The address the live connection used, when one is up.
  var connectedHost: @Sendable () async -> String? = { nil }
  /// Runs a long-lived command and yields its stdout line by line. The default
  /// fails at once, which callers treat as "this Mac can't stream".
  var stream: @Sendable (_ command: String, HostConfig) -> AsyncThrowingStream<String, any Error> = { _, _ in
    AsyncThrowingStream { $0.finish(throwing: RemoteConnectionError.notConfigured) }
  }
}

extension RemoteClient: DependencyKey {
  static let liveValue = RemoteClient(
    snapshot: { try await fetchSnapshot($0, dialsWhileSuspended: false) },
    run: { command, config in
      let data = try await RemoteConnection.shared.run(command, config: config)
      return String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    },
    disconnect: { await RemoteConnection.shared.disconnect() },
    setDialsSuspended: { RemoteConnection.shared.setDialsSuspended($0) },
    runInBackground: { command, config in
      let data = try await RemoteConnection.shared.run(command, config: config, dialsWhileSuspended: true)
      return String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    },
    snapshotInBackground: { try await fetchSnapshot($0, dialsWhileSuspended: true) },
    connectedHost: { await RemoteConnection.shared.connectedHost },
    stream: { command, config in RemoteConnection.shared.lines(command, config: config) }
  )

  private static func fetchSnapshot(_ config: HostConfig, dialsWhileSuspended: Bool) async throws -> RemoteSnapshot {
    let data = try await RemoteConnection.shared.run(
      config.commands.snapshot(), config: config, dialsWhileSuspended: dialsWhileSuspended)
    let snapshot = try RemoteCoding.decoder().decode(RemoteSnapshot.self, from: data)
    guard snapshot.protocolVersion <= RemoteProtocol.version else {
      throw RemoteConnectionError.unsupportedMac(protocolVersion: snapshot.protocolVersion)
    }
    return snapshot
  }

  static let testValue = RemoteClient(
    snapshot: { _ in throw RemoteConnectionError.notConfigured },
    run: { _, _ in "" },
    disconnect: {}
  )
}

extension DependencyValues {
  var remoteClient: RemoteClient {
    get { self[RemoteClient.self] }
    set { self[RemoteClient.self] = newValue }
  }
}
