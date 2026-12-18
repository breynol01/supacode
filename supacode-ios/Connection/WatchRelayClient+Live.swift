import Dependencies
import SupacodeWatchKit

/// Fork (watch app, issue #74 phase 2): the phone's end of the watch relay.
/// The SSH key and connection stay here; the watch only sends requests.
extension WatchRelayClient: @retroactive DependencyKey {
  public static let liveValue = WatchConnectivityRelay.client
}
