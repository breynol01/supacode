import Dependencies
import Foundation
import SupacodeRemoteKit

/// Fork (watch app, issue #74 phase 2): the link between the watch and the
/// phone. Both ends use the same interface; each app registers the live value
/// (`WatchConnectivityRelay.client`). The Mac has no counterpart.
public struct WatchRelayClient: Sendable {
  /// A counterpart app is installed on the paired device.
  public var isAvailable: @Sendable () async -> Bool
  /// What the other side sends, for as long as the stream is read.
  public var messages: @Sendable () -> AsyncStream<RemoteWatchMessage>
  /// False when the message could not be handed to the other side.
  public var send: @Sendable (RemoteWatchMessage) async -> Bool

  public init(
    isAvailable: @escaping @Sendable () async -> Bool,
    messages: @escaping @Sendable () -> AsyncStream<RemoteWatchMessage>,
    send: @escaping @Sendable (RemoteWatchMessage) async -> Bool
  ) {
    self.isAvailable = isAvailable
    self.messages = messages
    self.send = send
  }
}

extension WatchRelayClient: TestDependencyKey {
  /// No watch: quiet, so a test of a feature that scopes the relay need not stub it.
  public static let testValue = WatchRelayClient(
    isAvailable: { false },
    messages: { AsyncStream { $0.finish() } },
    send: { _ in false }
  )
}

extension DependencyValues {
  public var watchRelayClient: WatchRelayClient {
    get { self[WatchRelayClient.self] }
    set { self[WatchRelayClient.self] = newValue }
  }
}
