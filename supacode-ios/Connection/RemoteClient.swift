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
  /// The address the live connection used, when one is up.
  var connectedHost: @Sendable () async -> String? = { nil }
}

extension RemoteClient: DependencyKey {
  static let liveValue = RemoteClient(
    snapshot: { config in
      let data = try await RemoteConnection.shared.run(config.commands.snapshot(), config: config)
      let snapshot = try RemoteCoding.decoder().decode(RemoteSnapshot.self, from: data)
      guard snapshot.protocolVersion <= RemoteProtocol.version else {
        throw RemoteConnectionError.unsupportedMac(protocolVersion: snapshot.protocolVersion)
      }
      return snapshot
    },
    run: { command, config in
      let data = try await RemoteConnection.shared.run(command, config: config)
      return String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    },
    disconnect: { await RemoteConnection.shared.disconnect() },
    connectedHost: { await RemoteConnection.shared.connectedHost }
  )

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
