import Dependencies
import SupacodeWatchKit

/// Fork (watch app, issue #74 phase 2): the watch's end of the relay. It
/// holds no SSH key; every request goes to the iPhone.
extension WatchRelayClient: @retroactive DependencyKey {
  public static let liveValue = WatchConnectivityRelay.client
}
